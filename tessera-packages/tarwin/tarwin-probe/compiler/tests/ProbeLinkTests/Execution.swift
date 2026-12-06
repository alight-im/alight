import Foundation
import ProbeLink
import Synchronization
import TarwinProbe
import TarwinProbeEntries

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// What an architecture port does around a probe image, on the host: map the
// helper vector and the text the way the kernel does, report the current
// frame to the helper entries, and call the entry. Only an x64 host can run
// the x64 text the compiler emits; elsewhere `LoadedProbe` cannot be made.

/// Hits on the host all run as CPU zero, one at a time.
let hostHit = NSLock()
nonisolated(unsafe) var hostFrames: UnsafeMutablePointer<ProbeHelperFrames>? = nil
/// When set, the port reports no running hit.
nonisolated(unsafe) var hostFramesHidden = false

/// When set, hits run through this dispatcher and it reports the frame.
nonisolated(unsafe) var hostDispatcher: UnsafeMutablePointer<ProbeDispatcher>? = nil

@_cdecl("tarwin_probe_current_frame")
func hostCurrentFrame() -> UnsafeMutableRawPointer? {
  if let hostDispatcher { return hostDispatcher.pointee.currentFrame(cpu: 0) }
  guard !hostFramesHidden, let frames = hostFrames,
    let frame = frames.pointee.current(cpu: 0)
  else { return nil }
  return UnsafeMutableRawPointer(frame)
}

func hostFrameTable() -> UnsafeMutablePointer<ProbeHelperFrames> {
  if let frames = hostFrames { return frames }
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(ProbeHelperFrames.storageBytes(cpus: 1)!), alignment: 16)
  let frames = UnsafeMutablePointer<ProbeHelperFrames>.allocate(capacity: 1)
  frames.initialize(to: ProbeHelperFrames(storage: storage, cpus: 1)!)
  hostFrames = frames
  return frames
}

final class LoadedProbe {
  let base: UnsafeMutableRawPointer
  let bytes: Int
  let entry: @convention(c) (UnsafePointer<UInt64>) -> UInt64
  let entryAddress: UInt64

  init?(code: [UInt8], entryOffset: UInt64) {
    #if arch(x86_64)
      let page = Int(ProbeHelperVector.pageBytes)
      bytes = page + (code.count + page - 1) / page * page
      guard
        let mapped = mmap(
          nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0),
        mapped != MAP_FAILED
      else { return nil }
      base = mapped
      guard
        ProbeHelperVector.fill(
          UnsafeMutableRawBufferPointer(start: mapped, count: page),
          stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000,
          entry: probeHelperEntryAddress)
      else { return nil }
      code.withUnsafeBytes { (mapped + page).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
      guard mprotect(mapped, page, PROT_READ) == 0,
        mprotect(mapped + page, bytes - page, PROT_READ | PROT_EXEC) == 0
      else { return nil }
      entryAddress = UInt64(UInt(bitPattern: mapped + page + Int(entryOffset)))
      entry = unsafeBitCast(
        mapped + page + Int(entryOffset), to: (@convention(c) (UnsafePointer<UInt64>) -> UInt64).self)
    #else
      return nil
    #endif
  }

  deinit { munmap(base, bytes) }

  var textBase: UInt64 { UInt64(UInt(bitPattern: base)) + ProbeHelperVector.pageBytes }
}

/// The maps of the fixture probes, in fixed storage for a test's lifetime:
/// map 0 an array of 64 words, map 1 a ring of two-word records, map 2 a
/// hash table.
final class HostMaps {
  let elements = UnsafeMutablePointer<ProbeElementMap>.allocate(capacity: 1)
  let ring = UnsafeMutablePointer<ProbeRingMap>.allocate(capacity: 1)
  let hash = UnsafeMutablePointer<ProbeHashMap>.allocate(capacity: 1)
  let locks = UnsafeMutablePointer<ProbeMapLock>.allocate(capacity: 3)
  let head = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
  let tail = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
  let bindings = UnsafeMutableBufferPointer<ProbeMapBinding>.allocate(capacity: 3)
  let elementBytes: UnsafeMutableRawBufferPointer
  let ringBytes: UnsafeMutableRawBufferPointer
  let hashBytes: UnsafeMutableRawBufferPointer

  init(hashCapacity: UInt64 = 1024) {
    elementBytes = .allocate(byteCount: 64 * 8, alignment: 8)
    ringBytes = .allocate(byteCount: 1024 * 16, alignment: 8)
    hashBytes = .allocate(
      byteCount: Int(hashCapacity * ProbeHashMap.entryBytes), alignment: 8)
    elements.initialize(
      to: ProbeElementMap(
        shape: ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8), cpus: 1,
        byteQuota: 64 * 8, slots: elementBytes)!)
    ring.initialize(
      to: ProbeRingMap(
        shape: ProbeMapShape(kind: .ring, capacity: 1024, elementSize: 16),
        byteQuota: 1024 * 16, slots: ringBytes)!)
    hash.initialize(
      to: ProbeHashMap(
        capacity: hashCapacity, byteQuota: hashCapacity * ProbeHashMap.entryBytes,
        slots: hashBytes)!)
    for index in 0..<3 { (locks + index).initialize(to: ProbeMapLock()) }
    head.initialize(to: Atomic(0))
    tail.initialize(to: Atomic(0))
    bindings.initializeElement(
      at: 0, to: ProbeMapBinding(map: .elements(elements), lock: UnsafePointer(locks)))
    bindings.initializeElement(
      at: 1,
      to: ProbeMapBinding(
        map: .ring(ring, head: UnsafePointer(head), tail: UnsafePointer(tail)),
        lock: UnsafePointer(locks + 1)))
    bindings.initializeElement(
      at: 2,
      to: ProbeMapBinding(
        map: .hash(hash, key: (0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210)),
        lock: UnsafePointer(locks + 2)))
  }

  deinit {
    elementBytes.deallocate()
    ringBytes.deallocate()
    hashBytes.deallocate()
    elements.deallocate()
    ring.deallocate()
    hash.deallocate()
    locks.deallocate()
    head.deallocate()
    tail.deallocate()
    bindings.deallocate()
  }

  func word(_ bytes: UnsafeMutableRawBufferPointer, _ index: Int) -> UInt64 {
    bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)
  }

  func frame(hook: ProbeHook, packet: UnsafeRawBufferPointer = .init(start: nil, count: 0))
    -> ProbeHelperFrame
  {
    ProbeHelperFrame(hook: hook, cpu: 0, maps: UnsafeBufferPointer(bindings), packet: packet)!
  }

  /// One hit of `probe` with `lanes` as its context.
  func hit(
    _ probe: LoadedProbe, hook: ProbeHook, lanes: [UInt64], packet: [UInt8] = []
  ) -> UInt64 {
    hostHit.lock()
    defer { hostHit.unlock() }
    let frames = hostFrameTable()
    return packet.withUnsafeBytes { packet in
      lanes.withUnsafeBufferPointer { lanes in
        var frame = self.frame(hook: hook, packet: packet)
        // Through the entry trampoline, as the kernel enters an image.
        return frames.pointee.run(
          &frame, entry: probe.entryAddress, context: UnsafeRawPointer(lanes.baseAddress!))
      }
    }
  }
}
