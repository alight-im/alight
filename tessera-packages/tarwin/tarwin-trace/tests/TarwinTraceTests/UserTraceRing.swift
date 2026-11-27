import Testing

@testable import TarwinTrace

private func utCat(_ i: UInt64) -> UInt8 { UInt8(97 + Int(i)) }
private func utName(_ i: UInt64) -> UInt8 { UInt8(110 + Int(i)) }
private func utArg(_ i: UInt64) -> UInt8 { UInt8(1 + Int(i)) }

/// A canonical user trace ring in test storage, with both the thread's and
/// the trace service's ends.
final class TestUserTraceRing {
  let storage: RingStorage
  let memory: UserTraceRingMemory
  let view: UserTraceRingView
  var producer: UserTraceProducer
  var drain: UserTraceDrain

  init?(capacity: UInt64, thread: UInt64 = 44) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity) else { return nil }
    let storage = RingStorage(bytes: bytes)
    guard let memory = UserTraceRingMemory(region: storage.buffer, capacity: capacity),
      let view = UserTraceRingView(mapping: storage.buffer),
      let producer = UserTraceProducer(thread: thread, capacity: capacity),
      let drain = UserTraceDrain(capacity: capacity)
    else { return nil }
    self.storage = storage
    self.memory = memory
    self.view = view
    self.producer = producer
    self.drain = drain
  }

  // Forwarders: test macros cannot capture a noncopyable value.
  func write(
    enabled: Bool = true, thread: UInt64 = 44, monotonic: UInt64 = 99,
    kind: UserTraceKind = .counter, value: UInt64 = 44, phase: UInt8 = 0,
    categoryBytes: UInt64 = 3, nameBytes: UInt64 = 4, argsBytes: UInt64 = 0
  ) -> UserTraceWriteResult {
    let result = producer.write(
      enabled: enabled, currentThread: thread,
      { monotonic },
      kind, value, phase,
      categoryBytes, utCat,
      nameBytes, utName,
      argsBytes, utArg,
      tail: { memory.consumed() },
      writeByte: { memory.write($0, $1, $2) },
      publish: { memory.publish($0) })
    if result == .full { memory.countDropped() }
    return result
  }

  func takeOne(accept: Bool = true) -> (result: UserTraceDrainResult, slot: UInt64?, header: UserTraceRecordHeader?, record: UserTraceRecord?) {
    var takenSlot: UInt64?
    var takenHeader: UserTraceRecordHeader?
    var takenRecord: UserTraceRecord?
    let result = drain.step(
      head: view.head(),
      copyByte: { view.copyByte($0, $1) },
      sink: { slot, record in
        if accept {
          takenSlot = slot
          takenHeader = record.header
          takenRecord = record
        }
        return accept
      },
      releaseTail: { view.releaseTail($0) })
    return (result, takenSlot, takenHeader, takenRecord)
  }
}

@Test func userTraceRingLayoutIsCanonicalAndZeroesReusedMemory() throws {
  #expect(UserTraceRingLayout.regionBytes(capacity: 63) == nil)
  #expect(UserTraceRingLayout.regionBytes(capacity: 96) == nil)
  #expect(UserTraceRingLayout.regionBytes(capacity: 65_537) == nil)
  #expect(UserTraceRingLayout.regionBytes(capacity: 64) == 4096 + 64 * UserTraceLayout.recordBytes)

  let bytes = try #require(UserTraceRingLayout.regionBytes(capacity: 64))
  let storage = RingStorage(bytes: bytes + 4096)
  let unaligned = UnsafeMutableRawBufferPointer(
    start: storage.buffer.baseAddress! + 16, count: Int(bytes))
  #expect(UserTraceRingMemory(region: unaligned, capacity: 64) == nil)

  let memory = try #require(UserTraceRingMemory(region: storage.buffer, capacity: 64))
  let view = try #require(UserTraceRingView(mapping: storage.buffer))
  #expect(memory.capacity == 64 && view.capacity == 64)
  #expect(view.head() == 0 && view.tail() == 0 && view.dropped == 0)
  #expect(storage.buffer[0] == 0x54 && storage.buffer[1] == 0x55)
  #expect(storage.buffer[2] == 0x54 && storage.buffer[3] == 0x52)
  #expect(storage.buffer[4] == 1 && storage.buffer[5] == 0)
  #expect(storage.buffer[6] == 0 && storage.buffer[7] == 1)
  #expect(storage.buffer[8] == 64 && storage.buffer[9..<16].allSatisfy { $0 == 0 })
  #expect(storage.buffer[16..<Int(bytes)].allSatisfy { $0 == 0 })
}

@Test func userTraceEventsPublishedByTheThreadAreDrainedAndReleasedByTheService() throws {
  let box = try #require(TestUserTraceRing(capacity: 64))
  #expect(box.write(enabled: false, thread: 45) == .disabled)
  #expect(box.write(enabled: true, thread: 45) == .wrongThread)
  #expect(box.view.head() == 0 && box.view.dropped == 0)

  #expect(box.write(kind: .instant, value: 0, argsBytes: 2) == .stored)
  #expect(box.view.head() == 1)
  let first = box.takeOne()
  #expect(first.result == .progress)
  #expect(first.slot == 0)
  let header = try #require(first.header)
  #expect(header.kind == .instant && header.monotonicNanos == 99)
  let record = try #require(first.record)
  #expect(header.categoryBytes == 3 && header.nameBytes == 4 && header.argsBytes == 2)
  #expect(box.view.copyByte(0, 32) == 97 && box.view.copyByte(0, 33) == 98)
  #expect(box.view.copyByte(0, 35) == 110 && box.view.copyByte(0, 39) == 1)
  box.memory.write(0, 32, 65)
  #expect(record.byte(32) == 97 && record.byte(record.header.nameOffset) == 110)
  #expect(box.view.tail() == 1)
  #expect(box.takeOne().result == .empty)

  #expect(box.write(monotonic: 100) == .stored)
  #expect(box.view.head() == 2)
  #expect(box.takeOne().result == .progress)
  #expect(box.view.tail() == 2)

  // A replacement trace service resumes at the tail its predecessor released,
  // rather than treating the ring's whole history as corruption.
  #expect(box.write(monotonic: 101) == .stored)
  guard var resumed = UserTraceDrain(capacity: 64, consumed: box.view.tail()) else {
    Issue.record("user trace drain did not resume")
    return
  }
  var monotonic: UInt64 = 0
  let result = resumed.step(
    head: box.view.head(),
    copyByte: { box.view.copyByte($0, $1) },
    sink: { _, record in
      monotonic = record.header.monotonicNanos
      return true
    },
    releaseTail: { box.view.releaseTail($0) })
  #expect(result == .progress && monotonic == 101)
  #expect(box.view.tail() == 3)
}

@Test func aFullUserTraceRingDropsNewEventsAndRecoversAfterTheServiceTakesRecords() throws {
  let box = try #require(TestUserTraceRing(capacity: 64))
  for index in 0..<64 as Range<UInt64> {
    #expect(box.write(monotonic: index) == .stored)
  }
  #expect(box.write(monotonic: 64) == .full)
  #expect(box.write(monotonic: 65) == .full)
  #expect(box.view.head() == 64 && box.view.tail() == 0 && box.view.dropped == 2)

  var taken: [UInt64] = []
  while true {
    let one = box.takeOne()
    if one.result != .progress { break }
    taken.append(one.header?.monotonicNanos ?? UInt64.max)
  }
  #expect(taken.count == 64)
  #expect(taken.first == 0 && taken.last == 63)
  #expect(box.view.tail() == 64)
  #expect(box.write(monotonic: 66) == .stored)
  #expect(box.view.head() == 65)
  #expect(box.takeOne().header?.monotonicNanos == 66)
}

@Test func userTraceDrainBackpressureAndMalformedEvidenceNeverAdvanceTheSharedTail() throws {
  let box = try #require(TestUserTraceRing(capacity: 64))
  #expect(box.write() == .stored)
  let blocked = box.takeOne(accept: false)
  #expect(blocked.result == .backpressure)
  #expect(blocked.slot == nil && box.view.tail() == 0)
  #expect(box.takeOne().result == .progress)
  #expect(box.view.tail() == 1)

  #expect(box.write(monotonic: 100) == .stored)
  let slot = (box.view.head() - 1) & (box.view.capacity - 1)
  box.memory.write(slot, 0, 0)
  #expect(box.takeOne().result == .invalid)
  #expect(box.view.tail() == 1)

  // A hostile or torn head never makes the service skip evidence.
  box.memory.write(slot, 0, 1)
  ringWord(box.storage.buffer.baseAddress!, UserTraceRingLayout.headOffset).pointee.store(
    box.drain.consumed + box.view.capacity + 1, ordering: .releasing)
  #expect(box.takeOne().result == .invalid)
  #expect(box.view.tail() == 1)
  ringWord(box.storage.buffer.baseAddress!, UserTraceRingLayout.headOffset).pointee.store(0, ordering: .releasing)
  #expect(box.takeOne().result == .invalid)
}

@Test func userTraceRingViewRejectsWrongHeadersAndShortMappings() throws {
  let bytes = try #require(UserTraceRingLayout.regionBytes(capacity: 64))
  let storage = RingStorage(bytes: bytes)
  _ = try #require(UserTraceRingMemory(region: storage.buffer, capacity: 64))
  #expect(UserTraceRingView(mapping: storage.buffer) != nil)

  storage.buffer[0] = 0
  #expect(UserTraceRingView(mapping: storage.buffer) == nil)
  storage.buffer[0] = 0x54
  storage.buffer[4] = 2
  #expect(UserTraceRingView(mapping: storage.buffer) == nil)
  storage.buffer[4] = 1
  storage.buffer[12] = 1
  #expect(UserTraceRingView(mapping: storage.buffer) == nil)
  storage.buffer[12] = 0

  let short = UnsafeMutableRawBufferPointer(
    start: storage.buffer.baseAddress, count: Int(bytes) - 1)
  #expect(UserTraceRingView(mapping: short) == nil)
}

/// The composed thread end in test storage.
private final class TestUserTraceThreadRing {
  let storage: RingStorage
  var ring: UserTraceThreadRing

  init?(capacity: UInt64, thread: UInt64 = 77) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity) else { return nil }
    let storage = RingStorage(bytes: bytes)
    guard let ring = UserTraceThreadRing(region: storage.buffer, capacity: capacity, thread: thread)
    else { return nil }
    self.storage = storage
    self.ring = ring
  }

  func write(
    enabled: Bool = true, thread: UInt64 = 77, monotonic: UInt64 = 500,
    kind: UserTraceKind = .counter, value: UInt64 = 9, phase: UInt8 = 0,
    categoryBytes: UInt64 = 3, nameBytes: UInt64 = 4, argsBytes: UInt64 = 0
  ) -> UserTraceWriteResult {
    ring.write(
      enabled: enabled, currentThread: thread, { monotonic }, kind, value, phase,
      categoryBytes, utCat, nameBytes, utName, argsBytes, utArg)
  }

  func view() -> UserTraceRingView? { UserTraceRingView(mapping: storage.buffer) }
}

@Test func userTraceThreadRingComposesCanonicalMemoryPublicationAndDropCounting() throws {
  let box = try #require(TestUserTraceThreadRing(capacity: 64))
  let view = try #require(box.view())
  #expect(view.head() == 0 && view.tail() == 0 && view.dropped == 0)

  var evaluated = false
  let disabled = box.ring.write(
    enabled: false, currentThread: 77,
    {
      evaluated = true
      return 0
    }, .instant, 0, 0, 1, { _ in evaluated = true; return 65 }, 1, { _ in 66 }, 0, { _ in 0 })
  #expect(disabled == .disabled && !evaluated && view.head() == 0 && view.dropped == 0)
  #expect(box.write(thread: 78) == .wrongThread && view.head() == 0 && view.dropped == 0)

  #expect(box.write(monotonic: 501) == .stored)
  #expect(view.head() == 1 && view.dropped == 0)
  guard var drain = UserTraceDrain(capacity: 64) else {
    Issue.record("a user trace drain has valid geometry")
    return
  }
  var seen: UInt64 = 0
  let drained = drain.step(
    head: view.head(), copyByte: { view.copyByte($0, $1) },
    sink: { _, record in
      seen = record.header.monotonicNanos
      return true
    }, releaseTail: { view.releaseTail($0) })
  #expect(drained == .progress && seen == 501 && view.tail() == 1)

  var published = view.head()
  let fullHead = view.tail() + 64
  while published < fullHead {
    #expect(box.write(monotonic: 600 + published) == .stored)
    published += 1
  }
  #expect(box.write(monotonic: 700) == .full)
  #expect(box.write(monotonic: 701) == .full)
  #expect(view.head() == fullHead && view.dropped == 2)
  #expect(box.write(enabled: false, monotonic: 702) == .disabled && view.dropped == 2)

  #expect(drain.step(
    head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _, _ in true },
    releaseTail: { view.releaseTail($0) }) == .progress)
  #expect(box.write(monotonic: 703) == .stored)
  #expect(view.head() == fullHead + 1 && view.dropped == 2)
}

@Test func userTraceServiceRingResumesAtPublishedTailAndNeverSkipsBackpressure() throws {
  let box = try #require(TestUserTraceThreadRing(capacity: 64))
  #expect(box.write(monotonic: 900) == .stored)
  #expect(box.write(monotonic: 901) == .stored)
  guard var service = UserTraceServiceRing(mapping: box.storage.buffer) else {
    Issue.record("a canonical user trace ring did not compose its service end")
    return
  }
  #expect(service.drain.consumed == 0)

  #expect(service.step(sink: { _, _ in false }) == .backpressure)
  #expect(service.view.tail() == 0 && service.drain.consumed == 0)
  var seen: UInt64 = 0
  #expect(service.step(sink: { _, record in
    seen = record.header.monotonicNanos
    return true
  }) == .progress)
  #expect(seen == 900 && service.view.tail() == 1)

  // A replacement service starts where the shared tail says the predecessor
  // finished, not at the oldest record still present in the ring.
  guard var replacement = UserTraceServiceRing(mapping: box.storage.buffer) else {
    Issue.record("a replacement service end did not compose")
    return
  }
  #expect(replacement.drain.consumed == 1)
  #expect(replacement.step(sink: { _, record in
    seen = record.header.monotonicNanos
    return true
  }) == .progress)
  #expect(seen == 901 && replacement.view.tail() == 2)
  #expect(replacement.step(sink: { _, _ in true }) == .empty)
}
