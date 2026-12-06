import TarwinTrace
import Testing

@testable import PerfettoExport

@Test func kernelTraceProducerDrainsExactPerfettoBytesAfterBackpressure() throws {
  guard var producer = TraceProducer(capacity: 64) else {
    Issue.record("trace producer")
    return
  }
  guard var drain = TraceDrain(source: .kernelCPU, capacity: 64, track: 7) else {
    Issue.record("drain")
    return
  }
  var slots = [UInt64: TraceRecord]()
  var head: UInt64 = 0
  var tail: UInt64 = 0
  for i in 0..<70 {
    let event = KernelEvent.interrupt(number: 37, phase: .exit)
    let record = event.record(monotonicNanos: UInt64(i))!
    let pushed = producer.push(record, tail, { slots[$0] = $1 }, { head = $0 })
    #expect(pushed)
    let (name, fields) = kernelEventDescription(event)
    let expected = perfettoEvent(
      7, UInt64(i), .instant, "kernel", name, 0, annotations: fields)
    let wait = drain.step(
      head: head, copy: { slots[$0] }, counterTrack: { _ in nil }, sink: { _ in false },
      releaseTail: { _ in Issue.record("early tail") })
    #expect(wait == .backpressure && drain.consumed == tail)
    let read = drain.step(
      head: head, copy: { slots[$0] }, counterTrack: { _ in nil }, sink: { $0 == expected },
      releaseTail: { tail = $0 })
    #expect(read == .progress && tail == head)
  }
}

@Test func userRingCannotForgeKernelEventsOrSelectArbitraryTracks() throws {
  guard var d = TraceDrain(source: .userThread, capacity: 64, track: 4) else {
    Issue.record("drain")
    return
  }
  var publishes = 0
  func step(_ kind: TraceKind, _ time: UInt64, _ head: UInt64, _ counter: UInt64?) -> DrainResult {
    d.step(
      head: head,
      copy: { _ in TraceRecord(monotonicNanos: time, kind: kind, subject: 9, value: 22) },
      counterTrack: { _ in counter }, sink: { _ in true }, releaseTail: { _ in publishes += 1 })
  }
  #expect(step(.fault, 1, 1, nil) == .invalid)
  #expect(step(.userCounter, 1, 1, 4) == .invalid)
  #expect(step(.userBegin, 2, 65, nil) == .invalid)
  #expect(step(.userCounter, 2, 1, 5) == .progress)
  #expect(step(.userEnd, 1, 2, nil) == .invalid)
  #expect(step(.userInstant, 3, 0, nil) == .invalid)
  #expect(step(.userEnd, 3, 1, nil) == .empty)
  #expect(publishes == 1)
}

@Test func fixedUserTraceRecordExportsCategoryNameFlowAndOpaqueArguments() throws {
  guard var drain = TraceDrain(source: .userThread, capacity: 64, track: 4) else {
    Issue.record("drain")
    return
  }
  var record = [UInt8](repeating: 0, count: 256)
  let flowEncoded = encodeUserTraceRecord(
    9, .flow, 77, 1,
    3, { UInt8(97 + Int($0)) },
    4, { UInt8(110 + Int($0)) },
    0, { _ in 0 },
    { record[Int($0)] = $1 })
  #expect(flowEncoded)
  var tail: UInt64 = 0
  let expected = perfettoEvent(
    4, 9, .instant, "abc", "nopq", 77, flow: 77, terminateFlow: false)
  let first = drain.stepUser(
    head: 1, copyByte: { slot, index in slot == 0 ? record[Int(index)] : nil },
    counterTrack: { _, _ in nil }, sink: { $0 == expected }, releaseTail: { tail = $0 })
  #expect(first == .progress && tail == 1)

  var instant = [UInt8](repeating: 0, count: 256)
  let instantEncoded = encodeUserTraceRecord(
    10, .instant, 0, 0,
    3, { UInt8(97 + Int($0)) },
    4, { UInt8(110 + Int($0)) },
    2, { UInt8(1 + Int($0)) },
    { instant[Int($0)] = $1 })
  #expect(instantEncoded)
  let expectedInstant = perfettoEvent(
    4, 10, .instant, "abc", "nopq", 0, argsHex: "0102")
  #expect(drain.stepUser(
    head: 2, copyByte: { slot, index in slot == 1 ? instant[Int(index)] : nil },
    counterTrack: { _, _ in nil }, sink: { $0 == expectedInstant }, releaseTail: { tail = $0 })
    == .progress)
  #expect(tail == 2)
  #expect(drain.stepUser(
    head: 3, copyByte: { _, _ in nil },
    counterTrack: { _, _ in nil }, sink: { _ in true }, releaseTail: { _ in }) == .invalid)
  #expect(tail == 2)
}

@Test func userCounterUsesServiceInternedCounterTrack() throws {
  guard var drain = TraceDrain(source: .userThread, capacity: 64, track: 4) else {
    Issue.record("drain")
    return
  }
  var record = [UInt8](repeating: 0, count: 256)
  let counterEncoded = encodeUserTraceRecord(
    3, .counter, 44, 0,
    3, { UInt8(97 + Int($0)) },
    4, { UInt8(110 + Int($0)) },
    0, { _ in 0 },
    { record[Int($0)] = $1 })
  #expect(counterEncoded)
  var tail: UInt64 = 0
  var seenCategory = ""
  var seenName = ""
  let rejected = drain.stepUser(
    head: 1, copyByte: { _, i in record[Int(i)] },
    counterTrack: { category, name in
      seenCategory = category
      seenName = name
      return 4
    }, sink: { _ in true }, releaseTail: { tail = $0 })
  #expect(rejected == .invalid && seenCategory == "abc" && seenName == "nopq")
  #expect(tail == 0)
  let expected = perfettoEvent(9, 3, .counter, "abc", "nopq", 44)
  #expect(drain.stepUser(
    head: 1, copyByte: { _, i in record[Int(i)] },
    counterTrack: { _, _ in 9 }, sink: { $0 == expected }, releaseTail: { tail = $0 })
    == .progress)
  #expect(tail == 1)
}

@Test func kernelWireDrainValidatesCanonicalBytesBeforeExportingOrAdvancing() throws {
  guard var drain = TraceDrain(source: .kernelCPU, capacity: 64, track: 7) else {
    Issue.record("drain")
    return
  }
  let event = KernelEvent.block(device: 5, request: 99, operation: .write, phase: .completion)
  let record = event.record(monotonicNanos: 12)!
  var slot = [UInt8](repeating: 0, count: Int(KernelTraceWireLayout.recordBytes))
  #expect(encodeKernelTraceRecord(record, { slot[Int($0)] = $1 }))
  var tail: UInt64 = 0
  let (name, fields) = kernelEventDescription(event)
  let expected = perfettoEvent(7, 12, .instant, "kernel", name, 0, annotations: fields)
  let progress = drain.stepKernel(
    head: 1, copyByte: { at, index in at == 0 ? slot[Int(index)] : nil },
    sink: { $0 == expected }, releaseTail: { tail = $0 })
  #expect(progress == .progress && tail == 1 && drain.consumed == 1)

  slot[3] = 1
  let invalid = drain.stepKernel(
    head: 2, copyByte: { _, index in slot[Int(index)] },
    sink: { _ in true }, releaseTail: { _ in Issue.record("advanced malformed bytes") })
  #expect(invalid == .invalid && drain.consumed == 1)

  guard var userDrain = TraceDrain(source: .userThread, capacity: 64, track: 4) else {
    Issue.record("drain")
    return
  }
  slot[3] = 0
  #expect(
    userDrain.stepKernel(
      head: 1, copyByte: { _, index in slot[Int(index)] }, sink: { _ in true },
      releaseTail: { _ in }) == .invalid)
}

private let exportedKernelEvents: [KernelEvent] = [
  .contextSwitch(previousThread: 4, nextThread: 5),
  .wakeUp(thread: 5, wakerThread: 4),
  .interrupt(number: 33, phase: .entry),
  .interrupt(number: 33, phase: .exit),
  .systemCall(thread: 5, number: 12, phase: .entry, status: 0),
  .systemCall(thread: 5, number: 12, phase: .exit, status: 3),
  .pageFault(thread: 5, address: 0x7000_1234, access: .read, user: true),
  .pageFault(thread: 5, address: 0x7000_1234, access: .write, user: true),
  .pageFault(thread: 5, address: 0x7000_1234, access: .execute, user: true),
  .block(device: 2, request: 9, operation: .read, phase: .request),
  .block(device: 2, request: 9, operation: .read, phase: .completion),
  .block(device: 2, request: 9, operation: .write, phase: .request),
  .block(device: 2, request: 9, operation: .flush, phase: .request),
  .block(device: 2, request: 9, operation: .discard, phase: .request),
  .block(device: 2, request: 9, operation: .writeZeroes, phase: .request),
  .block(device: 2, request: 9, operation: .forcedWrite, phase: .request),
  .block(device: 2, request: 9, operation: .zone, phase: .request),
  .block(device: 2, request: 9, operation: .atomicWrite, phase: .request),
  .network(interface: 1, direction: .ingress, transportProtocol: 6, byteCount: 1500),
  .network(interface: 1, direction: .egress, transportProtocol: 6, byteCount: 1500),
  .fenceSignal(fence: 8, status: 0),
  .powerState(domain: 0, previous: 1, next: 2),
]

@Test func everyKernelEventClassExportsUnderItsOwnNameWithItsIdentifiers() throws {
  // A viewer filters by name: the phase, direction, access and operation must
  // each be distinguishable there, and no identifier may be lost on the way.
  var names = Set<String>()
  for event in exportedKernelEvents {
    let (name, fields) = kernelEventDescription(event)
    #expect(names.insert(name).inserted, "two kernel events export as \(name)")
    #expect(Set(fields.map(\.0)).count == fields.count)

    guard var drain = TraceDrain(source: .kernelCPU, capacity: 64, track: 7) else {
      Issue.record("drain")
      return
    }
    var slot = [UInt8](repeating: 0, count: Int(KernelTraceWireLayout.recordBytes))
    let record = try #require(event.record(monotonicNanos: 5))
    #expect(encodeKernelTraceRecord(record, { slot[Int($0)] = $1 }))
    var exported: [UInt8] = []
    let result = drain.stepKernel(
      head: 1, copyByte: { _, index in slot[Int(index)] },
      sink: {
        exported = $0
        return true
      }, releaseTail: { _ in })
    #expect(result == .progress)
    #expect(exported == perfettoEvent(7, 5, .instant, "kernel", name, 0, annotations: fields))
    // Each annotation is in the packet, so it differs from the bare event.
    #expect(exported.count > perfettoEvent(7, 5, .instant, "kernel", name, 0).count)
  }
}

@Test func kernelRecordThatIsNotAnEventIsNeverExported() throws {
  guard var drain = TraceDrain(source: .kernelCPU, capacity: 64, track: 7) else {
    Issue.record("drain")
    return
  }
  // A system-call record with no phase: no kernel emit site can write it.
  let record = TraceRecord(monotonicNanos: 3, kind: .syscall, subject: 5, value: 12 << 8)
  var slot = [UInt8](repeating: 0, count: Int(KernelTraceWireLayout.recordBytes))
  #expect(encodeKernelTraceRecord(record, { slot[Int($0)] = $1 }))
  let result = drain.stepKernel(
    head: 1, copyByte: { _, index in slot[Int(index)] },
    sink: { _ in
      Issue.record("exported a malformed kernel event")
      return true
    }, releaseTail: { _ in Issue.record("advanced past a malformed kernel event") })
  #expect(result == .invalid && drain.consumed == 0)
}

// Section 28.2 end to end: kernel emit sites write the shared per-CPU ring
// memory, and the trace service drains the mapped region to Perfetto packets
// without any other channel between the two.
@Test func eventsEmittedIntoSharedRingMemoryDrainToTheirPerfettoPackets() throws {
  let bytes = try #require(KernelTraceRings.storageBytes(cpus: 2, capacity: 64))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
  defer { storage.deallocate() }
  guard let rings = KernelTraceRings(storage: storage, cpus: 2, capacity: 64) else {
    Issue.record("rings")
    return
  }
  for kind in [TraceKind.contextSwitch, .block, .wake] { _ = rings.gate.set(kind, enabled: true) }
  let emitted: [(UInt64, TraceKind, KernelEvent)] = [
    (0, .wake, .wakeUp(thread: 8, wakerThread: 0)),
    (1, .block, .block(device: 3, request: 70, operation: .atomicWrite, phase: .request)),
    (0, .contextSwitch, .contextSwitch(previousThread: 0, nextThread: 8)),
    (1, .block, .block(device: 3, request: 70, operation: .atomicWrite, phase: .completion)),
    (1, .block, .block(device: 3, request: 71, operation: .zone, phase: .request)),
    (1, .block, .block(device: 3, request: 72, operation: .forcedWrite, phase: .request)),
  ]
  var results = [KernelTraceEmitResult]()
  for (index, (cpu, kind, event)) in emitted.enumerated() {
    results.append(rings.emit(kind, cpu: cpu, at: { 5_000 + UInt64(index) }, event: { event }))
  }
  #expect(results.allSatisfy { $0 == .stored })
  for cpu in 0..<2 as Range<UInt64> {
    let region = rings.ringRegion(cpu: cpu)
    let view = try #require(region.flatMap { KernelTraceRingView(mapping: $0) })
    guard var drain = TraceDrain(source: .kernelCPU, capacity: view.capacity, track: 20 + cpu)
    else {
      Issue.record("drain")
      return
    }
    var packets = [[UInt8]]()
    while true {
      let step = drain.stepKernel(
        head: view.head(), copyByte: { view.copyByte($0, $1) },
        sink: {
          packets.append($0)
          return true
        }, releaseTail: { view.releaseTail($0) })
      if step != .progress {
        #expect(step == .empty)
        break
      }
    }
    var expected = [[UInt8]]()
    for (index, (owner, _, event)) in emitted.enumerated() where owner == cpu {
      let (name, fields) = kernelEventDescription(event)
      expected.append(
        perfettoEvent(
          20 + cpu, 5_000 + UInt64(index), .instant, "kernel", name, 0, annotations: fields))
    }
    #expect(packets == expected)
    // Everything drained was released back to the kernel.
    let consumed = drain.consumed
    #expect(consumed == view.head())
  }
  // The three block operations added for the block layer keep distinct names.
  let names = [KernelBlockOperation.atomicWrite, .zone, .forcedWrite, .write].map {
    kernelEventDescription(.block(device: 1, request: 1, operation: $0, phase: .request)).0
  }
  #expect(Set(names).count == 4)
}
