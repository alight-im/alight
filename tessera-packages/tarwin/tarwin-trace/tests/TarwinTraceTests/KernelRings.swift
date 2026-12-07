import Testing

@testable import TarwinTrace

/// Page-aligned ring storage for a test, released when the test ends.
final class RingStorage {
  let buffer: UnsafeMutableRawBufferPointer
  init(bytes: UInt64, fill: UInt8 = 0xA5) {
    buffer = .allocate(byteCount: Int(bytes), alignment: 4096)
    buffer.initializeMemory(as: UInt8.self, repeating: fill)
  }
  deinit { buffer.deallocate() }
}

/// The rings of a test machine with the storage they live in.
final class TestRings {
  let storage: RingStorage
  let rings: KernelTraceRings
  init?(cpus: UInt64, capacity: UInt64) {
    guard let bytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: capacity) else {
      return nil
    }
    let storage = RingStorage(bytes: bytes)
    guard let rings = KernelTraceRings(storage: storage.buffer, cpus: cpus, capacity: capacity)
    else { return nil }
    self.storage = storage
    self.rings = rings
  }

  // Forwarders: test macros cannot capture a noncopyable value.
  func enable(_ kind: TraceKind) -> Bool { rings.gate.set(kind, enabled: true) }
  func unattended(_ unattended: Bool) -> Bool { rings.setUnattended(unattended) }
  func capacity() -> Int { Int(rings.capacity) }
  func region(_ cpu: UInt64) -> UnsafeMutableRawBufferPointer? { rings.ringRegion(cpu: cpu) }
  func view(_ cpu: UInt64) -> KernelTraceRingView? {
    region(cpu).flatMap { KernelTraceRingView(mapping: $0) }
  }
  func emit(
    _ kind: TraceKind, cpu: UInt64, at: () -> UInt64, event: () -> KernelEvent
  ) -> KernelTraceEmitResult {
    rings.emit(kind, cpu: cpu, at: at, event: event)
  }
  func emitDetailed(
    _ kind: TraceKind, cpu: UInt64, at: () -> UInt64, event: () -> KernelEvent
  ) -> KernelTraceEmit {
    rings.emitDetailed(kind, cpu: cpu, at: at, event: event)
  }
}

/// What the trace service reads from one ring: every published record from
/// `tail`, released as it goes.
func drainRecords(_ view: KernelTraceRingView, from tail: inout UInt64) -> [TraceRecord] {
  var records = [TraceRecord]()
  let head = view.head()
  while tail < head {
    let slot = tail & (view.capacity - 1)
    guard let record = parseKernelTraceRecord({ view.copyByte(slot, $0) ?? 0xFF }) else { break }
    records.append(record)
    tail += 1
    view.releaseTail(tail)
  }
  return records
}

@Test func eventsEmittedOnACPUReachOnlyThatCPUsSharedRing() throws {
  let box = try #require(TestRings(cpus: 4, capacity: 64))
  for kind in [TraceKind.contextSwitch, .wake, .interrupt] { #expect(box.enable(kind)) }
  let emitted: [(UInt64, TraceKind, KernelEvent)] = [
    (0, .contextSwitch, .contextSwitch(previousThread: 11, nextThread: 12)),
    (2, .wake, .wakeUp(thread: 12, wakerThread: 11)),
    (2, .interrupt, .interrupt(number: 33, phase: .entry)),
    (3, .contextSwitch, .contextSwitch(previousThread: 0, nextThread: 40)),
    (2, .interrupt, .interrupt(number: 33, phase: .exit)),
  ]
  var clock: UInt64 = 1000
  for (cpu, kind, event) in emitted {
    clock += 10
    #expect(box.emit(kind, cpu: cpu, at: { clock }, event: { event }) == .stored)
  }
  for cpu in 0..<4 as Range<UInt64> {
    let view = try #require(box.view(cpu))
    #expect(view.cpu == cpu && view.capacity == 64 && view.lost == 0)
    var tail: UInt64 = 0
    let records = drainRecords(view, from: &tail)
    let expected = emitted.filter { $0.0 == cpu }.map { $0.2 }
    #expect(records.compactMap { KernelEvent($0) } == expected)
    #expect(records.map(\.monotonicNanos) == records.map(\.monotonicNanos).sorted())
  }
  #expect(box.region(4) == nil)
  #expect(box.emit(.wake, cpu: 4, at: { 1 }, event: { .wakeUp(thread: 1, wakerThread: 0) }) == .wrongCPU)
}

@Test func anUntracedClassRunsNeitherTheClockNorTheEventAndWritesNothing() throws {
  let box = try #require(TestRings(cpus: 1, capacity: 64))
  #expect(box.enable(.block))
  var ran = 0
  let result = box.emit(
    .fault, cpu: 0,
    at: {
      ran += 1
      return 5
    },
    event: {
      ran += 1
      return .pageFault(thread: 1, page: 2, access: .read, user: true)
    })
  let view = try #require(box.view(0))
  #expect(result == .disabled && ran == 0 && view.head() == 0 && view.lost == 0)
  // An event of another class than the site's own is refused, not recorded.
  #expect(
    box.emit(.block, cpu: 0, at: { 5 }, event: { .interrupt(number: 1, phase: .entry) })
      != .stored)
  #expect(view.head() == 0)
}

@Test func aFullRingLosesNewEventsCountsThemAndRecoversWhenTheServiceCatchesUp() throws {
  let box = try #require(TestRings(cpus: 1, capacity: 64))
  #expect(box.enable(.fence))
  let view = try #require(box.view(0))
  var results = [KernelTraceEmitResult]()
  for index in 0..<70 as Range<UInt64> {
    results.append(
      box.emit(.fence, cpu: 0, at: { index }, event: { .fenceSignal(fence: index + 1, status: 0) }))
  }
  #expect(results.prefix(64).allSatisfy { $0 == .stored })
  #expect(results.suffix(6).allSatisfy { $0 == .full })
  #expect(view.head() == 64 && view.lost == 6)
  var tail: UInt64 = 0
  let first = drainRecords(view, from: &tail)
  // The oldest records survive; the lost ones are the newest.
  #expect(first.map(\.subject) == Array(1...64))
  #expect(
    box.emit(.fence, cpu: 0, at: { 100 }, event: { .fenceSignal(fence: 100, status: 7) })
      == .stored)
  let second = drainRecords(view, from: &tail)
  #expect(second.compactMap { KernelEvent($0) } == [.fenceSignal(fence: 100, status: 7)])
  #expect(view.lost == 6)
}

@Test func aTailNoConsumerCouldHaveReachedMakesTheRingFullAndNeverMovesAWrite() throws {
  let box = try #require(TestRings(cpus: 2, capacity: 64))
  #expect(box.enable(.power))
  let region = try #require(box.region(0))
  let view = try #require(KernelTraceRingView(mapping: region))
  let neighbour = try #require(box.region(1))
  let before = Array(box.storage.buffer)
  for tail in [1, 65, UInt64.max, 1 << 40] as [UInt64] {
    view.releaseTail(tail)
    #expect(
      box.emit(.power, cpu: 0, at: { 9 }, event: { .powerState(domain: 0, previous: 0, next: 1) })
        == .full)
  }
  #expect(view.head() == 0 && view.lost == 4)
  // Nothing but the service's own tail word and the loss counter changed.
  let after = Array(box.storage.buffer)
  let base = box.storage.buffer.baseAddress!
  let ringStart = base.distance(to: region.baseAddress!)
  // (The kernel's private per-CPU state sits before the first ring.)
  let changed = before.indices.filter { $0 >= ringStart && before[$0] != after[$0] }
  #expect(
    changed.allSatisfy {
      ($0 >= ringStart + 128 && $0 < ringStart + 136) || ($0 >= ringStart + 192 && $0 < ringStart + 200)
    })
  #expect(Array(neighbour) == Array(before[base.distance(to: neighbour.baseAddress!)...].prefix(neighbour.count)))
  view.releaseTail(0)
  #expect(
    box.emit(.power, cpu: 0, at: { 9 }, event: { .powerState(domain: 0, previous: 0, next: 1) })
      == .stored)
}

@Test func aSiteReadingOlderThanTheRingsNewestRecordIsRecordedAtTheNewestInstant() throws {
  let box = try #require(TestRings(cpus: 1, capacity: 64))
  #expect(box.enable(.wake))
  let wake = KernelEvent.wakeUp(thread: 3, wakerThread: 0)
  #expect(box.emit(.wake, cpu: 0, at: { 500 }, event: { wake }) == .stored)
  #expect(box.emit(.wake, cpu: 0, at: { 420 }, event: { wake }) == .stored)
  #expect(box.emit(.wake, cpu: 0, at: { 501 }, event: { wake }) == .stored)
  let view = try #require(box.view(0))
  var tail: UInt64 = 0
  #expect(drainRecords(view, from: &tail).map(\.monotonicNanos) == [500, 500, 501])
}

@Test func anEmissionArrivingInsideAnotherOnTheSameRingIsLostAndTheOuterOneIsIntact() throws {
  let box = try #require(TestRings(cpus: 2, capacity: 64))
  #expect(box.enable(.interrupt))
  #expect(box.enable(.fault))
  var inner = [KernelTraceEmitResult]()
  let outer = box.emit(
    .fault, cpu: 0, at: { 10 },
    event: {
      // An interrupt taken while the fault record is being built: on the
      // same ring it is lost, on another CPU's ring it is not.
      inner.append(
        box.emit(.interrupt, cpu: 0, at: { 11 }, event: { .interrupt(number: 5, phase: .entry) }))
      inner.append(
        box.emit(.interrupt, cpu: 1, at: { 11 }, event: { .interrupt(number: 5, phase: .entry) }))
      return .pageFault(thread: 8, page: 0x4000, access: .write, user: true)
    })
  #expect(outer == .stored && inner == [.reentered, .stored])
  let view = try #require(box.view(0))
  var tail: UInt64 = 0
  #expect(
    drainRecords(view, from: &tail).compactMap { KernelEvent($0) }
      == [.pageFault(thread: 8, page: 0x4000, access: .write, user: true)])
  #expect(view.lost == 1)
  // The ring is writable again once the outer emission is over.
  #expect(
    box.emit(.interrupt, cpu: 0, at: { 12 }, event: { .interrupt(number: 5, phase: .exit) })
      == .stored)
}

@Test func aNewRingShowsTheServiceNothingOfWhatItsMemoryHeldBefore() throws {
  let bytes = try #require(KernelTraceRingLayout.regionBytes(capacity: 128))
  let storage = RingStorage(bytes: bytes, fill: 0xEE)
  let ring = try #require(KernelTraceRingMemory(region: storage.buffer, cpu: 9, capacity: 128))
  let view = try #require(KernelTraceRingView(mapping: storage.buffer))
  #expect(view.cpu == 9 && view.capacity == 128 && view.head() == 0 && view.lost == 0)
  #expect(ring.consumed() == 0)
  for slot in 0..<128 as Range<UInt64> {
    for index in 0..<KernelTraceWireLayout.recordBytes {
      #expect(view.copyByte(slot, index) == 0)
    }
  }
  #expect(view.copyByte(128, 0) == nil && view.copyByte(0, KernelTraceWireLayout.recordBytes) == nil)
  // Writes outside the ring are dropped, not wrapped into it.
  ring.write(128, 0, 0x7F)
  ring.write(0, KernelTraceWireLayout.recordBytes, 0x7F)
  #expect(!storage.buffer.contains(0x7F))
}

@Test func ringStorageThatIsMisalignedTooSmallOrOfInvalidGeometryIsRefused() throws {
  let bytes = try #require(KernelTraceRingLayout.regionBytes(capacity: 64))
  let storage = RingStorage(bytes: bytes * 2)
  let whole = storage.buffer
  let short = UnsafeMutableRawBufferPointer(rebasing: whole[0..<Int(bytes) - 1])
  let skewed = UnsafeMutableRawBufferPointer(rebasing: whole[8...])
  #expect(KernelTraceRingMemory(region: short, cpu: 0, capacity: 64) == nil)
  #expect(KernelTraceRingMemory(region: skewed, cpu: 0, capacity: 64) == nil)
  #expect(KernelTraceRingMemory(region: whole, cpu: 4096, capacity: 64) == nil)
  for capacity in [0, 32, 96, 131_072] as [UInt64] {
    #expect(KernelTraceRingLayout.regionBytes(capacity: capacity) == nil)
    #expect(KernelTraceRingMemory(region: whole, cpu: 0, capacity: capacity) == nil)
    #expect(KernelTraceRings.storageBytes(cpus: 1, capacity: capacity) == nil)
  }
  #expect(KernelTraceRings.storageBytes(cpus: 0, capacity: 64) == nil)
  #expect(KernelTraceRings.storageBytes(cpus: 4097, capacity: 64) == nil)
  var built = false
  if let rings = KernelTraceRings(storage: short, cpus: 1, capacity: 64) {
    built = rings.cpuCount != 0
  }
  #expect(!built)
}

@Test func theServiceRefusesAMappingThatIsNotAVersionOneRing() throws {
  let bytes = try #require(KernelTraceRingLayout.regionBytes(capacity: 64))
  let storage = RingStorage(bytes: bytes)
  _ = try #require(KernelTraceRingMemory(region: storage.buffer, cpu: 1, capacity: 64))
  #expect(KernelTraceRingView(mapping: storage.buffer) != nil)
  // The mapping must hold every record slot the header claims.
  let short = UnsafeMutableRawBufferPointer(rebasing: storage.buffer[0..<Int(bytes) - 4096])
  #expect(KernelTraceRingView(mapping: short) == nil)
  // Magic, version, record size and capacity are each checked: a changed
  // byte in any of them is refused, and so is a CPU no machine has.
  for offset in Array(0..<12) + [13] {
    let saved = storage.buffer[offset]
    storage.buffer[offset] = saved ^ 0x80
    #expect(KernelTraceRingView(mapping: storage.buffer) == nil, "header byte \(offset)")
    storage.buffer[offset] = saved
  }
  #expect(KernelTraceRingView(mapping: storage.buffer) != nil)
}

@Test func kernelTraceWaitingPublicationIsExplicitAndExactlyOnce() throws {
  let box = try #require(TestRings(cpus: 1, capacity: 64))
  #expect(box.enable(.contextSwitch))
  let view = try #require(box.view(0))
  let event = KernelEvent.contextSwitch(previousThread: 1, nextThread: 2)
  #expect(!view.waiting)
  #expect(box.emitDetailed(.contextSwitch, cpu: 0, at: { 10 }, event: { event }).result == .stored)
  #expect(!view.waiting)

  view.announceWaiting()
  #expect(view.waiting)
  let disabled = box.emitDetailed(.wake, cpu: 0, at: { 11 }, event: { .wakeUp(thread: 2, wakerThread: 1) })
  #expect(disabled.result == .disabled && !disabled.wakeReader && view.waiting)

  let waking = box.emitDetailed(.contextSwitch, cpu: 0, at: { 12 }, event: { event })
  #expect(waking.result == .stored && waking.wakeReader && !view.waiting)
  let second = box.emitDetailed(.contextSwitch, cpu: 0, at: { 13 }, event: { event })
  #expect(second.result == .stored && !second.wakeReader && !view.waiting)
  #expect(view.head() == 3 && view.lost == 0)
}
