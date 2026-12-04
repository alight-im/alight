import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinObject
import TarwinProbe
import TarwinSyscall
import TarwinTrace

// Kernel code the instrumentation tests compare LibTessera with, wrapped so
// a test names no kernel type: the canonical probe image, the kernel's
// sample writer and parser, and a ring map with the kernel's own consumer.
// `Probe.attach` runs against the kernel's provider in ProbeKernel.swift
// and the performance-session calls in SessionKernel.swift.
// This file does not import LibTesseraNative, whose domain types carry the
// same names as the kernel's.

private func put(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64, _ width: Int) {
  for i in 0..<width { bytes[at + i] = UInt8((value >> (UInt64(i) * 8)) & 255) }
}

/// The canonical probe container of PR-016: one read/execute load at
/// 0x1000 holding sixteen bytes of text, the manifest section, the section
/// names and four section headers.
func makeProbeImage(
  architecture: ProbeArchitecture, hook: ProbeHook, point: UInt64, maps: [ProbeMapShape]
) -> [UInt8] {
  let manifest = Int(ProbeManifestLayout.headerBytes) + maps.count * Int(ProbeManifestLayout.mapBytes)
  let names = 0x1010 + manifest
  let strings: [UInt8] = [0] + Array(".text".utf8) + [0] + Array(".tarwin.probe".utf8) + [0]
    + Array(".shstrtab".utf8) + [0]
  let headers = (names + strings.count + 7) & ~7
  var bytes = [UInt8](repeating: 0, count: headers + 4 * 64)
  bytes[0] = 0x7f
  bytes[1] = 69
  bytes[2] = 76
  bytes[3] = 70
  bytes[4] = 2
  bytes[5] = 1
  bytes[6] = 1
  put(&bytes, 16, 3, 2)
  put(&bytes, 18, architecture == .aarch64 ? 183 : architecture == .x64 ? 62 : 243, 2)
  put(&bytes, 20, 1, 4)
  put(&bytes, 24, 0x1000, 8)
  put(&bytes, 32, 0x40, 8)
  put(&bytes, 40, UInt64(headers), 8)
  put(&bytes, 52, 64, 2)
  put(&bytes, 54, 56, 2)
  put(&bytes, 56, 1, 2)
  put(&bytes, 58, 64, 2)
  put(&bytes, 60, 4, 2)
  put(&bytes, 62, 3, 2)
  put(&bytes, 0x40, 1, 4)
  put(&bytes, 0x44, 5, 4)
  put(&bytes, 0x48, 0x1000, 8)
  put(&bytes, 0x50, 0x1000, 8)
  put(&bytes, 0x60, 0x10, 8)
  put(&bytes, 0x68, 0x10, 8)
  put(&bytes, 0x70, 0x1000, 8)
  let pad: [UInt8]
  switch architecture {
  case .x64: pad = [0xf3, 0x0f, 0x1e, 0xfa]
  case .aarch64: pad = [0x5f, 0x24, 0x03, 0xd5]
  case .rv64: pad = [0x17, 0, 0, 0]
  }
  for entry in [0, 8] {
    for i in pad.indices { bytes[0x1000 + entry + i] = pad[i] }
  }
  let encoded = encodeProbeManifest(
    hook: hook, hookIdentifier: point, architecture: architecture,
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    hardening: ProbeHardeningPolicy.minimumWord(for: architecture),
    worstCaseCost: 19, mapCount: UInt64(maps.count), map: { maps[Int($0)] },
    write: { at, byte in
      bytes[0x1010 + Int(at)] = byte
      return true
    })
  precondition(encoded)
  for i in strings.indices { bytes[names + i] = strings[i] }
  func section(
    _ index: Int, name: UInt64, type: UInt64, flags: UInt64, address: UInt64, offset: UInt64,
    size: UInt64, alignment: UInt64
  ) {
    let at = headers + index * 64
    put(&bytes, at, name, 4)
    put(&bytes, at + 4, type, 4)
    put(&bytes, at + 8, flags, 8)
    put(&bytes, at + 16, address, 8)
    put(&bytes, at + 24, offset, 8)
    put(&bytes, at + 32, size, 8)
    put(&bytes, at + 48, alignment, 8)
  }
  section(1, name: 1, type: 1, flags: 6, address: 0x1000, offset: 0x1000, size: 0x10, alignment: 16)
  section(
    2, name: 7, type: 1, flags: 0, address: 0, offset: 0x1010, size: UInt64(manifest),
    alignment: 8)
  section(
    3, name: 21, type: 3, flags: 0, address: 0, offset: UInt64(names),
    size: UInt64(strings.count), alignment: 1)
  return bytes
}

// The kernel's own sample writer and parser, so a test names no kernel type.

/// One sample record as the kernel writes it; empty when it writes none.
func kernelSampleRecord(
  time: UInt64, target: UInt64, backend: UInt8, sampledPC: UInt64, frames: [UInt64],
  shadows: [UInt64]
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let length = writePerformanceSample(
    time, target, backend: PerformanceSampleBackend(rawValue: backend)!, sampledPC: sampledPC,
    firstFrame: frames.isEmpty ? 0 : 1,
    frameStep: { frame in
      frame <= UInt64(frames.count) ? (frame == UInt64(frames.count) ? 0 : frame + 1, frames[Int(frame) - 1]) : nil
    },
    shadowPC: { $0 < UInt64(shadows.count) ? shadows[Int($0)] : nil },
    capacity: UInt64(bytes.count),
    write: { at, byte in
      bytes[Int(at)] = byte
      return true
    })
  return Array(bytes[0..<Int(length)])
}

/// What the kernel's parser makes of a record: its two counts, or nil.
func kernelParsesSample(_ bytes: [UInt8]) -> (frames: Int, shadows: Int)? {
  guard let header = parsePerformanceSample(UInt64(bytes.count), { bytes[Int($0)] }) else {
    return nil
  }
  return (Int(header.frameCount), Int(header.shadowCount))
}

/// A probe ring map as the kernel owns it: its storage, the head it
/// publishes and the tail its reader releases.
final class KernelRing {
  let slots: UnsafeMutableRawBufferPointer
  let head: UnsafeMutablePointer<Atomic<UInt64>>
  let tail: UnsafeMutablePointer<Atomic<UInt64>>
  var ring: ProbeRingMap
  let shape: ProbeMapShape
  var consumer: ProbeRingConsumer

  init?(capacity: UInt64, recordBytes: UInt64) {
    shape = ProbeMapShape(kind: .ring, capacity: capacity, elementSize: recordBytes)
    guard validProbeMapShape(shape), let consumer = ProbeRingConsumer(shape: shape) else {
      return nil
    }
    self.consumer = consumer
    slots = .allocate(byteCount: Int(capacity * recordBytes), alignment: 64)
    guard let ring = ProbeRingMap(shape: shape, byteQuota: 1 << 26, slots: slots) else {
      slots.deallocate()
      return nil
    }
    self.ring = ring
    head = .allocate(capacity: 1)
    head.initialize(to: Atomic(0))
    tail = .allocate(capacity: 1)
    tail.initialize(to: Atomic(0))
  }
  deinit {
    slots.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }

  var dropped: UInt64 { ring.dropped }
  var released: UInt64 { tail.pointee.load(ordering: .sequentiallyConsistent) }

  /// A probe on a tracepoint writes one record. False when the ring is full.
  func emit(_ record: [UInt8]) -> Bool {
    let head = head
    return ring.emit(
      hook: .tracepoint, bytes: record.count,
      consumed: tail.pointee.load(ordering: .acquiring), read: { record[$0] },
      publish: { head.pointee.store($0, ordering: .releasing) })
  }

  /// Something other than the kernel scribbles on the published count.
  func corruptHead(_ value: UInt64) { head.pointee.store(value, ordering: .sequentiallyConsistent) }

  /// The kernel's own consumer takes one record from the same ring:
  /// "empty", "invalid", or the record.
  func kernelConsume() -> (String, [UInt8]) {
    var taken: [UInt8] = []
    let slots = slots
    let tail = tail
    let size = UInt64(ring.recordBytes)
    let result = consumer.step(
      head: head.pointee.load(ordering: .acquiring),
      copyByte: { slot, offset in slots[Int(slot * size + offset)] },
      sink: { count, read in
        taken = (0..<count).map { read($0) }
        return true
      },
      releaseTail: { tail.pointee.store($0, ordering: .releasing) })
    switch result {
    case .empty: return ("empty", [])
    case .progress: return ("record", taken)
    default: return ("invalid", [])
    }
  }
}
