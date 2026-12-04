import Synchronization
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinProbe

private final class ProbeRingMemoryStorage {
  let buffer: UnsafeMutableRawBufferPointer

  init?(shape: ProbeMapShape, fill: UInt8 = 0xa5) {
    guard let bytes = ProbeRingMemoryLayout.memoryBytes(shape: shape) else { return nil }
    buffer = .allocate(byteCount: Int(bytes), alignment: 4096)
    buffer.initializeMemory(as: UInt8.self, repeating: fill)
  }

  deinit { buffer.deallocate() }
}

private func publishRingRecord(
  _ ring: inout ProbeRingMap, head: UnsafeMutablePointer<Atomic<UInt64>>,
  tail: UnsafeMutablePointer<Atomic<UInt64>>, value: UInt64
) -> Bool {
  ring.emit(
    hook: .audit, bytes: ring.recordBytes, consumed: tail.pointee.load(ordering: .acquiring),
    read: { index in
      let word = index < 8 ? value : value &+ 1
      return UInt8((word >> (UInt64(index & 7) * 8)) & 255)
    },
    publish: { head.pointee.store($0, ordering: .releasing) })
}

private func ringWord(
  _ storage: ProbeRingMemoryStorage, _ offset: UInt64
) -> UnsafeMutablePointer<Atomic<UInt64>> {
  probeRingMemoryWord(storage.buffer.baseAddress!, offset)
}

@Test func probeRingMemoryViewConsumesACompleteCanonicalRecord() {
  let shape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 8)
  guard let storage = ProbeRingMemoryStorage(shape: shape),
    initializeProbeRingMemory(storage.buffer, shape: shape),
    let slots = probeRingMemorySlots(storage.buffer, shape: shape),
    var ring = ProbeRingMap(shape: shape, byteQuota: UInt64(slots.count), slots: slots),
    var view = ProbeRingMemoryView(mapping: storage.buffer, shape: shape)
  else {
    Issue.record("valid shared probe ring did not initialize")
    return
  }
  #expect(slots.allSatisfy { $0 == 0 })
  let head = ringWord(storage, ProbeRingMemoryLayout.headOffset)
  let tail = ringWord(storage, ProbeRingMemoryLayout.tailOffset)
  #expect(publishRingRecord(&ring, head: head, tail: tail, value: 0x0123_4567_89ab_cdef))
  #expect(view.head() == 1)
  #expect(view.tail() == 0)

  var seen: [UInt8] = []
  #expect(
    view.step(sink: { count, byte in
      seen = (0..<count).map { byte($0) }
      return true
    }) == .progress)
  #expect(seen == [0xef, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23, 0x01])
  #expect(view.consumed == 1)
  #expect(view.tail() == 1)
  #expect(view.step(sink: { _, _ in true }) == .empty)
}

@Test func probeRingMemoryBackpressureDoesNotReleaseTheSharedTail() {
  let shape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 8)
  guard let storage = ProbeRingMemoryStorage(shape: shape),
    initializeProbeRingMemory(storage.buffer, shape: shape),
    let slots = probeRingMemorySlots(storage.buffer, shape: shape),
    var ring = ProbeRingMap(shape: shape, byteQuota: UInt64(slots.count), slots: slots),
    var view = ProbeRingMemoryView(mapping: storage.buffer, shape: shape)
  else {
    Issue.record("valid shared probe ring did not initialize")
    return
  }
  let head = ringWord(storage, ProbeRingMemoryLayout.headOffset)
  let tail = ringWord(storage, ProbeRingMemoryLayout.tailOffset)
  #expect(publishRingRecord(&ring, head: head, tail: tail, value: 17))

  var attempts = 0
  #expect(
    view.step(sink: { _, _ in
      attempts += 1
      return false
    }) == .backpressure)
  #expect(attempts == 1)
  #expect(view.consumed == 0)
  #expect(view.tail() == 0)
  #expect(view.step(sink: { _, _ in true }) == .progress)
  #expect(view.tail() == 1)
}

@Test func replacementProbeRingConsumerResumesAtTheSharedTail() {
  let shape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 8)
  guard let storage = ProbeRingMemoryStorage(shape: shape),
    initializeProbeRingMemory(storage.buffer, shape: shape),
    let slots = probeRingMemorySlots(storage.buffer, shape: shape),
    var ring = ProbeRingMap(shape: shape, byteQuota: UInt64(slots.count), slots: slots)
  else {
    Issue.record("valid shared probe ring did not initialize")
    return
  }
  let head = ringWord(storage, ProbeRingMemoryLayout.headOffset)
  let tail = ringWord(storage, ProbeRingMemoryLayout.tailOffset)
  #expect(publishRingRecord(&ring, head: head, tail: tail, value: 10))
  #expect(publishRingRecord(&ring, head: head, tail: tail, value: 20))

  do {
    guard var first = ProbeRingMemoryView(mapping: storage.buffer, shape: shape) else {
      Issue.record("first consumer did not initialize")
      return
    }
    #expect(first.step(sink: { _, _ in true }) == .progress)
    #expect(first.consumed == 1)
  }

  guard var replacement = ProbeRingMemoryView(mapping: storage.buffer, shape: shape) else {
    Issue.record("replacement consumer did not initialize")
    return
  }
  #expect(replacement.consumed == 1)
  var value: UInt64 = 0
  #expect(
    replacement.step(sink: { count, byte in
      for index in 0..<count { value |= UInt64(byte(index)) << (index * 8) }
      return true
    }) == .progress)
  #expect(value == 20)
  #expect(replacement.tail() == 2)
}

@Test func probeRingMemoryViewRejectsBadGeometryAndStaysInvalidAfterCorruption() {
  let shape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 8)
  guard let bytes = ProbeRingMemoryLayout.memoryBytes(shape: shape) else {
    Issue.record("valid ring shape did not size")
    return
  }
  let short = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes - 1), alignment: 4096)
  defer { short.deallocate() }
  short.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(!initializeProbeRingMemory(short, shape: shape))
  if ProbeRingMemoryView(mapping: short, shape: shape) != nil {
    Issue.record("short shared memory initialized a ring view")
  }

  guard let storage = ProbeRingMemoryStorage(shape: shape),
    initializeProbeRingMemory(storage.buffer, shape: shape)
  else {
    Issue.record("valid shared probe ring did not initialize")
    return
  }
  let head = ringWord(storage, ProbeRingMemoryLayout.headOffset)
  let tail = ringWord(storage, ProbeRingMemoryLayout.tailOffset)
  head.pointee.store(1, ordering: .releasing)
  tail.pointee.store(2, ordering: .releasing)
  if ProbeRingMemoryView(mapping: storage.buffer, shape: shape) != nil {
    Issue.record("incoherent shared cursors initialized a ring view")
  }

  tail.pointee.store(0, ordering: .releasing)
  guard let slots = probeRingMemorySlots(storage.buffer, shape: shape),
    var ring = ProbeRingMap(shape: shape, byteQuota: UInt64(slots.count), slots: slots),
    publishRingRecord(&ring, head: head, tail: tail, value: 31),
    var view = ProbeRingMemoryView(mapping: storage.buffer, shape: shape)
  else {
    Issue.record("valid shared probe ring view did not initialize")
    return
  }
  #expect(view.step(sink: { _, _ in true }) == .progress)
  #expect(view.consumed == 1)
  head.pointee.store(0, ordering: .releasing)
  #expect(view.step(sink: { _, _ in true }) == .invalid)
  let validAfterCorruption = view.valid
  #expect(!validAfterCorruption)
  head.pointee.store(1, ordering: .releasing)
  #expect(view.step(sink: { _, _ in true }) == .invalid)
}

private func probeRingBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for the §27.2 shared probe-ring service view. A step copies
/// one fixed record and publishes one tail; it must not scan prior records or
/// cost more because the ring carries long history or has the largest §32 ring
/// capacity.
@Test func probeRingMemoryViewCostDoesNotGrowWithCapacityOrHistory() {
  func cost(capacity: UInt64, history: Int) -> Double {
    let shape = ProbeMapShape(kind: .ring, capacity: capacity, elementSize: 16)
    guard let storage = ProbeRingMemoryStorage(shape: shape),
      initializeProbeRingMemory(storage.buffer, shape: shape),
      let slots = probeRingMemorySlots(storage.buffer, shape: shape),
      var ring = ProbeRingMap(shape: shape, byteQuota: UInt64(slots.count), slots: slots),
      var view = ProbeRingMemoryView(mapping: storage.buffer, shape: shape)
    else {
      Issue.record("valid shared probe ring did not initialize")
      return .infinity
    }
    let head = ringWord(storage, ProbeRingMemoryLayout.headOffset)
    let tail = ringWord(storage, ProbeRingMemoryLayout.tailOffset)
    var tick: UInt64 = 0
    for _ in 0..<history {
      tick &+= 1
      if !publishRingRecord(&ring, head: head, tail: tail, value: tick)
        || view.step(sink: { _, _ in true }) != .progress
      {
        Issue.record("history publication or drain failed")
        return .infinity
      }
    }

    let batch = 64
    let rounds = 16
    var elapsed: UInt64 = 0
    var drained = 0
    for _ in 0..<rounds {
      for _ in 0..<batch {
        tick &+= 1
        if !publishRingRecord(&ring, head: head, tail: tail, value: tick) {
          Issue.record("a drained ring stayed full")
          return .infinity
        }
      }
      let start = probeRingBenchmarkNanoseconds()
      while view.step(sink: { _, _ in true }) == .progress { drained += 1 }
      elapsed &+= probeRingBenchmarkNanoseconds() - start
    }
    if drained != batch * rounds {
      Issue.record("drained \(drained), expected \(batch * rounds)")
      return .infinity
    }
    return Double(elapsed) / Double(drained)
  }

  let small = cost(capacity: 64, history: 0)
  let large = cost(capacity: 65_536, history: 20_000)
  print("probe ring memory view: 64-record ring \(small) ns/record; 65,536-record ring after 20,000 records \(large) ns/record")
  // Each step performs the same bounded fixed-record copy. The allowance is
  // for shared-machine cache and scheduling noise, not for a scan of capacity
  // or history, which would exceed it by orders of magnitude.
  #expect(large <= small * 8 + 20_000)
}
