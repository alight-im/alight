import TarwinTrace
import Testing

@testable import PerfettoExport

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func userEvidenceNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func ueCat(_ i: UInt64) -> UInt8 { UInt8(97 + Int(i)) }
private func ueName(_ i: UInt64) -> UInt8 { UInt8(110 + Int(i)) }
private func ueArg(_ i: UInt64) -> UInt8 { UInt8(1 + Int(i)) }

/// One canonical user trace ring in test storage with its producing thread
/// end and the composed Perfetto export end.
private final class UserExportBox {
  let storage: UnsafeMutableRawBufferPointer
  var thread: UserTraceThreadRing
  var export: PerfettoUserTraceRing
  var allocator: PerfettoTrackAllocator

  init?(capacity: UInt64 = 64, thread: UInt64 = 44, counterCapacity: Int = 8) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    guard var allocator = PerfettoTrackAllocator(firstTrack: 3, counterCapacity: counterCapacity),
      let thread = UserTraceThreadRing(region: storage, capacity: capacity, thread: thread),
      let export = PerfettoUserTraceRing(mapping: storage, allocator: &allocator, label: "thread 44")
    else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.thread = thread
    self.export = export
    self.allocator = allocator
  }

  deinit { storage.deallocate() }

  // The thread end composes tail read, slot writes and publication itself;
  // this forwarder exists because test macros cannot capture noncopyable
  // values.
  func produce(
    monotonic: UInt64 = 99, kind: UserTraceKind = .instant, value: UInt64 = 0, phase: UInt8 = 0,
    categoryBytes: UInt64 = 3, nameBytes: UInt64 = 4, argsBytes: UInt64 = 0,
    categoryByte: (UInt64) -> UInt8 = ueCat
  ) -> UserTraceWriteResult {
    thread.write(
      enabled: true, currentThread: 44, { monotonic }, kind, value, phase,
      categoryBytes, categoryByte, nameBytes, ueName, argsBytes, ueArg)
  }

  func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    export.step(allocator: &allocator, sink: sink)
  }

  func drainOne() -> DrainResult { step { _ in true } }
}

@Test func userTraceRingExportsDeclarationBeforeFirstAcceptedEvent() throws {
  let box = try #require(UserExportBox())
  #expect(box.produce(monotonic: 99, kind: .instant, argsBytes: 2) == .stored)
  var packets: [[UInt8]] = []
  #expect(box.step { packet in packets.append(packet); return true } == .progress)
  #expect(packets.count == 2)
  #expect(packets[0] == box.export.declaration.packet)
  let expected = perfettoEvent(
    box.export.declaration.uuid, 99, .instant, "abc", "nopq", 0, argsHex: "0102")
  #expect(packets[1] == expected)
  #expect(box.export.declared && box.export.consumed == 1)
  #expect(box.drainOne() == .empty)
}

@Test func userTraceExportBackpressureNeverMovesTheSharedTailEarly() throws {
  let box = try #require(UserExportBox())
  #expect(box.produce(monotonic: 99, kind: .instant) == .stored)

  // A sink that refuses everything leaves the declaration unemitted.
  #expect(box.step { _ in false } == .backpressure)
  #expect(!box.export.declared && box.export.consumed == 0)

  // A sink that accepts the declaration but refuses the event publishes the
  // declaration exactly once; the retry carries no second declaration.
  var calls = 0
  #expect(
    box.step { _ in
      calls += 1
      return calls == 1
    } == .backpressure)
  #expect(box.export.declared && box.export.consumed == 0)
  var retried: [[UInt8]] = []
  #expect(box.step { packet in retried.append(packet); return true } == .progress)
  #expect(retried.count == 1)
  #expect(box.export.consumed == 1)
}

@Test func userTraceCountersInternServiceWideAndDeclareOnce() throws {
  let box = try #require(UserExportBox())
  #expect(box.produce(monotonic: 1, kind: .counter, value: 44, nameBytes: 4) == .stored)
  #expect(box.produce(monotonic: 2, kind: .counter, value: 45, nameBytes: 4) == .stored)
  var packets: [[UInt8]] = []
  #expect(box.step { packet in packets.append(packet); return true } == .progress)
  #expect(box.step { packet in packets.append(packet); return true } == .progress)
  // Thread declaration, one counter declaration, two counter events: the
  // repeated counter interns once and emits no second descriptor.
  #expect(packets.count == 4)
  #expect(packets[0] == box.export.declaration.packet)
  let counterTrack = box.export.declaration.uuid + 1
  #expect(packets[1] == perfettoTrack(counterTrack, "abc/nopq", true))
  #expect(packets[2] == perfettoEvent(counterTrack, 1, .counter, "abc", "nopq", 44))
  #expect(packets[3] == perfettoEvent(counterTrack, 2, .counter, "abc", "nopq", 45))
  #expect(box.export.consumed == 2)
}

@Test func userTraceCounterDeclarationFollowsOutputAcceptanceExactly() throws {
  let box = try #require(UserExportBox())
  #expect(box.produce(monotonic: 1, kind: .counter, value: 44, nameBytes: 4) == .stored)
  let counterTrack = box.export.declaration.uuid + 1
  let counterDeclaration = perfettoTrack(counterTrack, "abc/nopq", true)
  let counterEvent = perfettoEvent(counterTrack, 1, .counter, "abc", "nopq", 44)

  // The thread declaration is accepted but the counter declaration is
  // refused. Interning alone must not retire that descriptor: the retry has
  // to offer it again or the event could reach the consumer without its track.
  var firstCalls = 0
  #expect(
    box.step { _ in
      firstCalls += 1
      return firstCalls == 1
    } == .backpressure)
  #expect(box.export.declared && box.export.consumed == 0)

  // The retried descriptor is accepted but the event is not. That accepted
  // descriptor must not be emitted a second time on the next retry.
  var secondPackets: [[UInt8]] = []
  #expect(
    box.step { packet in
      guard secondPackets.isEmpty else { return false }
      secondPackets.append(packet)
      return true
    } == .backpressure)
  #expect(secondPackets == [counterDeclaration])
  #expect(box.export.consumed == 0)

  var thirdPackets: [[UInt8]] = []
  #expect(box.step { packet in thirdPackets.append(packet); return true } == .progress)
  #expect(thirdPackets == [counterEvent])
  #expect(box.export.consumed == 1)
}

@Test func userTraceCounterAtInterningCapacityIsInvalidEvidence() throws {
  let box = try #require(UserExportBox(counterCapacity: 0))
  #expect(box.produce(monotonic: 1, kind: .counter, value: 44) == .stored)
  var accepted = 0
  #expect(box.step { _ in accepted += 1; return true } == .invalid)
  #expect(box.export.consumed == 0)
}

@Test func userTraceMalformedEvidenceIsNeitherExportedNorConsumed() throws {
  let box = try #require(UserExportBox())
  // Category bytes that are not valid UTF-8 are still a canonical record on
  // the wire; the export refuses them as evidence.
  #expect(box.produce(monotonic: 1, kind: .instant, categoryByte: { _ in 0xff }) == .stored)
  #expect(box.step { _ in true } == .invalid)
  #expect(box.export.consumed == 0)

  // A timestamp going backwards on the thread's track is invalid evidence.
  let second = try #require(UserExportBox())
  #expect(second.produce(monotonic: 9, kind: .instant) == .stored)
  #expect(second.drainOne() == .progress)
  #expect(second.produce(monotonic: 8, kind: .instant) == .stored)
  #expect(second.step { _ in true } == .invalid)
  #expect(second.export.consumed == 1)
}

@Test func userTraceReplacementExportResumesAtThePublishedTail() throws {
  guard let bytes = UserTraceRingLayout.regionBytes(capacity: 64) else {
    Issue.record("geometry")
    return
  }
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
  defer { storage.deallocate() }
  guard var allocator = PerfettoTrackAllocator(firstTrack: 3, counterCapacity: 0),
    var thread = UserTraceThreadRing(region: storage, capacity: 64, thread: 44),
    var first = PerfettoUserTraceRing(mapping: storage, allocator: &allocator, label: "thread 44")
  else {
    Issue.record("construction")
    return
  }
  #expect(
    thread.write(
      enabled: true, currentThread: 44, { 1 }, .instant, 0, 0, 3, ueCat, 4, ueName, 0, ueArg)
      == .stored)
  #expect(first.step(allocator: &allocator, sink: { _ in true }) == .progress)
  #expect(first.consumed == 1)

  // The replacement service's export starts at the published tail: the
  // already taken record is not replayed, only the new one is.
  guard var second = PerfettoUserTraceRing(
    mapping: storage, allocator: &allocator, label: "thread 44")
  else {
    Issue.record("replacement")
    return
  }
  #expect(second.consumed == 1)
  #expect(second.step(allocator: &allocator, sink: { _ in true }) == .empty)
  #expect(
    thread.write(
      enabled: true, currentThread: 44, { 2 }, .instant, 0, 0, 3, ueCat, 4, ueName, 0, ueArg)
      == .stored)
  #expect(second.step(allocator: &allocator, sink: { _ in true }) == .progress)
  #expect(second.consumed == 2)
}

@Test func userTraceFlowAndCounterShapesExportExactly() throws {
  let box = try #require(UserExportBox())
  #expect(box.produce(monotonic: 5, kind: .flow, value: 77, phase: 1) == .stored)
  #expect(box.produce(monotonic: 6, kind: .flow, value: 77, phase: 2) == .stored)
  #expect(box.produce(monotonic: 7, kind: .begin) == .stored)
  #expect(box.produce(monotonic: 8, kind: .end, nameBytes: 0) == .stored)
  var packets: [[UInt8]] = []
  while true {
    let result = box.step { packet in
      packets.append(packet)
      return true
    }
    if result != .progress { break }
  }
  let track = box.export.declaration.uuid
  // One declaration, then the four events in ring order.
  #expect(packets.count == 5)
  #expect(packets[1] == perfettoEvent(track, 5, .instant, "abc", "nopq", 77, flow: 77))
  #expect(
    packets[2] == perfettoEvent(track, 6, .instant, "abc", "nopq", 77, flow: 77, terminateFlow: true))
  #expect(packets[3] == perfettoEvent(track, 7, .begin, "abc", "nopq", 0))
  #expect(packets[4] == perfettoEvent(track, 8, .end, "abc", "", 0))
}

/// Scale benchmark for the composed user-ring export: one step copies one
/// fixed 256-byte record, validates it and emits self-contained packets, so
/// the cost of a step may not grow with ring capacity or exported history.
@Test func userTraceExportCostDoesNotGrowWithCapacityOrHistory() {
  guard let bytes = UserTraceRingLayout.regionBytes(capacity: 65_536) else {
    Issue.record("geometry")
    return
  }
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
  defer { storage.deallocate() }
  guard var allocator = PerfettoTrackAllocator(firstTrack: 3, counterCapacity: 0),
    var thread = UserTraceThreadRing(region: storage, capacity: 65_536, thread: 44),
    var export = PerfettoUserTraceRing(mapping: storage, allocator: &allocator, label: "thread 44")
  else {
    Issue.record("construction")
    return
  }
  let iterations = 40_000
  let batch = 10_000
  var batchTimes: [UInt64] = []
  var packetBytes: UInt64 = 0
  var start = userEvidenceNanoseconds()
  for iteration in 0..<iterations {
    let written = thread.write(
      enabled: true, currentThread: 44, { UInt64(iteration + 1) }, .instant, 0, 0,
      3, ueCat, 4, ueName, 0, ueArg)
    if written != .stored {
      Issue.record("write \(written)")
      return
    }
    let result = export.step(allocator: &allocator) { packet in
      packetBytes &+= UInt64(packet.count)
      return true
    }
    if result != .progress {
      Issue.record("step \(result)")
      return
    }
    if (iteration + 1) % batch == 0 {
      batchTimes.append(userEvidenceNanoseconds() - start)
      start = userEvidenceNanoseconds()
    }
  }
  if packetBytes == 0 { Issue.record("no output") }
  guard let first = batchTimes.first, let last = batchTimes.last, batchTimes.count >= 2 else {
    Issue.record("batches")
    return
  }
  #expect(last < first * 2 + 20_000_000)
}
