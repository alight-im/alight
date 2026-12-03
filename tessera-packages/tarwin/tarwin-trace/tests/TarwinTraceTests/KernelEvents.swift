import Testing

@testable import TarwinTrace

private let everyKernelEvent: [KernelEvent] = [
  .contextSwitch(previousThread: 4, nextThread: 0),
  .contextSwitch(previousThread: 0, nextThread: UInt64.max),
  .wakeUp(thread: 5, wakerThread: 0),
  .wakeUp(thread: 5, wakerThread: 4),
  .interrupt(number: 33, phase: .entry),
  .interrupt(number: UInt64.max, phase: .exit),
  .systemCall(thread: 5, number: 0, phase: .entry, status: 0),
  .systemCall(
    thread: 5, number: KernelEvent.callNumberLimit - 1, phase: .exit, status: UInt32.max),
  .pageFault(thread: 5, page: 0x7000_1000, access: .read, user: false),
  .pageFault(thread: 5, page: ~KernelEvent.pageMask, access: .write, user: true),
  .pageFault(thread: 5, page: 0, access: .execute, user: true),
  .block(device: 2, request: 0, operation: .read, phase: .request),
  .block(
    device: 2, request: KernelEvent.packedFieldLimit - 1, operation: .writeZeroes,
    phase: .completion),
  .block(device: 2, request: 9, operation: .flush, phase: .request),
  .block(device: 2, request: 9, operation: .discard, phase: .completion),
  .block(device: 2, request: 9, operation: .write, phase: .completion),
  .block(device: 2, request: 9, operation: .forcedWrite, phase: .request),
  .block(device: 2, request: 9, operation: .zone, phase: .completion),
  .block(device: 2, request: 9, operation: .atomicWrite, phase: .request),
  .network(interface: 1, direction: .ingress, transportProtocol: 6, byteCount: 0),
  .network(
    interface: 1, direction: .egress, transportProtocol: 255,
    byteCount: KernelEvent.packedFieldLimit - 1),
  .fenceSignal(fence: 8, status: 0),
  .fenceSignal(fence: 8, status: UInt64.max),
  .powerState(domain: 0, previous: 0, next: UInt32.max),
  .powerState(domain: 3, previous: UInt32.max, next: 0),
]

@Test func everyKernelEventSurvivesTheRingBytesUnchanged() throws {
  var classes = Set<UInt8>()
  for event in everyKernelEvent {
    let record = try #require(event.record(monotonicNanos: 77))
    #expect(record.kind == event.kind && record.monotonicNanos == 77)
    classes.insert(record.kind.rawValue)
    var bytes = [UInt8](repeating: 0xaa, count: Int(KernelTraceWireLayout.recordBytes))
    #expect(encodeKernelTraceRecord(record, { bytes[Int($0)] = $1 }))
    let parsed = try #require(parseKernelTraceRecord({ bytes[Int($0)] }))
    #expect(KernelEvent(parsed) == event)
  }
  // All nine classes §28.2 names are covered.
  #expect(classes.count == 9)
}

@Test func pageFaultEventRecordsThePageOfAnyFaultingAddress() {
  let inside = KernelEvent.pageFault(thread: 1, address: 0x7000_1abc, access: .write, user: true)
  let start = KernelEvent.pageFault(thread: 1, address: 0x7000_1000, access: .write, user: true)
  #expect(inside == start && inside.record(monotonicNanos: 1) != nil)
}

@Test func eventWhoseFieldsDoNotFitTheRecordIsRefusedRatherThanTruncated() {
  let refused: [KernelEvent] = [
    .wakeUp(thread: 0, wakerThread: 1),
    .systemCall(thread: 1, number: 2, phase: .entry, status: 9),
    .systemCall(thread: 1, number: KernelEvent.callNumberLimit, phase: .entry, status: 0),
    .pageFault(thread: 1, page: 0x7000_1001, access: .read, user: true),
    .block(
      device: 1, request: KernelEvent.packedFieldLimit, operation: .read, phase: .request),
    .network(
      interface: 1, direction: .ingress, transportProtocol: 6,
      byteCount: KernelEvent.packedFieldLimit),
    .fenceSignal(fence: 0, status: 0),
  ]
  for event in refused {
    #expect(event.record(monotonicNanos: 1) == nil)
  }
}

@Test func recordNoEmitSiteCanProduceDecodesToNoEvent() throws {
  func decodes(_ kind: TraceKind, _ subject: UInt64, _ value: UInt64) -> Bool {
    KernelEvent(TraceRecord(monotonicNanos: 1, kind: kind, subject: subject, value: value)) != nil
  }
  // Take a valid record of each packed class and disturb one field.
  let syscall = try #require(
    KernelEvent.systemCall(thread: 1, number: 2, phase: .exit, status: 3)
      .record(monotonicNanos: 1))
  #expect(decodes(.syscall, 1, syscall.value))
  #expect(!decodes(.syscall, 1, syscall.value & ~0xff))  // no phase
  #expect(!decodes(.syscall, 1, syscall.value | 0xff))  // unknown phase
  let entry = try #require(
    KernelEvent.systemCall(thread: 1, number: 2, phase: .entry, status: 0)
      .record(monotonicNanos: 1))
  #expect(!decodes(.syscall, 1, entry.value | 1 << 32))  // status on entry

  let interrupt = try #require(
    KernelEvent.interrupt(number: 3, phase: .entry).record(monotonicNanos: 1))
  #expect(!decodes(.interrupt, 3, 0) && !decodes(.interrupt, 3, interrupt.value | 1 << 8))

  let fault = try #require(
    KernelEvent.pageFault(thread: 1, page: 0x1000, access: .read, user: true)
      .record(monotonicNanos: 1))
  #expect(!decodes(.fault, 1, fault.value & ~3) && !decodes(.fault, 1, fault.value | 8))

  let block = try #require(
    KernelEvent.block(device: 1, request: 2, operation: .read, phase: .request)
      .record(monotonicNanos: 1))
  #expect(!decodes(.block, 1, block.value & ~0xff) && !decodes(.block, 1, block.value | 0xff00))

  let network = try #require(
    KernelEvent.network(interface: 1, direction: .egress, transportProtocol: 6, byteCount: 9)
      .record(monotonicNanos: 1))
  #expect(!decodes(.network, 1, network.value & ~0xff))
  #expect(!decodes(.wake, 0, 1) && !decodes(.fence, 0, 0))
  for kind: TraceKind in [.userBegin, .userEnd, .userInstant, .userCounter] {
    #expect(!decodes(kind, 1, 1))
  }
}

@Test func emitSiteWritesOnlyTracedClassesAndDoesNoWorkForTheRest() throws {
  guard var ring = KernelTraceProducer(cpu: 2, capacity: 64) else {
    Issue.record("kernel trace producer initialization")
    return
  }
  let gate = KernelTraceGate()
  func trace(_ kind: TraceKind, _ enabled: Bool) -> Bool { gate.set(kind, enabled: enabled) }
  func traced(_ kind: TraceKind) -> Bool { gate.enabled(kind) }
  var backing = [UInt8](repeating: 0, count: 64 * Int(KernelTraceWireLayout.recordBytes))
  var built = 0
  var clockReads = 0
  var tailReads = 0
  var head: UInt64 = 0
  var now: UInt64 = 100
  func emit(
    _ kind: TraceKind, _ event: KernelEvent, cpu: UInt64 = 2, tail: UInt64 = 0
  ) -> KernelTraceEmitResult {
    ring.emit(
      kind, gate: gate, currentCpu: cpu,
      event: {
        built += 1
        return event
      },
      monotonic: {
        clockReads += 1
        return now
      },
      consumed: {
        tailReads += 1
        return tail
      },
      writeByte: { slot, index, byte in
        backing[Int(slot * KernelTraceWireLayout.recordBytes + index)] = byte
      },
      releaseHead: { head = $0 })
  }
  let wake = KernelEvent.wakeUp(thread: 9, wakerThread: 3)
  let fault = KernelEvent.pageFault(thread: 9, address: 0x5123, access: .write, user: true)

  #expect(emit(.wake, wake) == .disabled)
  #expect(built == 0 && clockReads == 0 && tailReads == 0 && head == 0)
  #expect(!trace(.userInstant, true))
  #expect(trace(.wake, true))
  #expect(traced(.wake) && !traced(.fault))
  #expect(emit(.fault, fault) == .disabled && built == 0)
  #expect(emit(.wake, wake) == .stored && head == 1)
  let stored = try #require(parseKernelTraceRecord({ backing[Int($0)] }))
  #expect(KernelEvent(stored) == wake && stored.monotonicNanos == 100)

  // A site reports its own class only, on its own CPU, in clock order.
  #expect(emit(.wake, fault) == .invalid)
  #expect(emit(.wake, .wakeUp(thread: 0, wakerThread: 0)) == .invalid)
  #expect(emit(.wake, wake, cpu: 1) == .wrongCPU)
  now = 99
  #expect(emit(.wake, wake) == .nonMonotonic)
  #expect(head == 1)

  #expect(trace(.fault, true))
  now = 101
  #expect(emit(.fault, fault) == .stored && head == 2)
  #expect(trace(.wake, false))
  #expect(!traced(.wake) && traced(.fault))
  #expect(emit(.wake, wake) == .disabled && head == 2)

  // A full ring drops the event and counts it; the service's records stay.
  for _ in 2..<64 { #expect(emit(.fault, fault) == .stored) }
  let before = backing
  #expect(emit(.fault, fault) == .full)
  let dropped = ring.dropped
  #expect(backing == before && head == 64 && dropped == 1)
  #expect(emit(.fault, fault, tail: 1) == .stored && head == 65)
}
