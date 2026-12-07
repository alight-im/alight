import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private struct RingCrashFixture: CrashSnapshot {
  var process: UInt64 = 77
  var thread: UInt64 = 88
  var runtimeCode: UInt32 = 0x8000_0012
  var crashCause: CrashReportCause = .exception
  var faultAddress: UInt64 = 0x1122_3344_5566_7788
  var retiredMemoryPage: UInt64 = 0
  var signingSource: UInt8 = 2
  var developerMode: UInt8 = 1
  var applicationIdentifierBytes: UInt16 = 4
  var developerTeamBytes: UInt16 = 3
  func applicationIdentifierByte(_ offset: UInt16) -> UInt8 { UInt8(97 + Int(offset)) }
  func developerTeamByte(_ offset: UInt16) -> UInt8 { UInt8(120 + Int(offset)) }
  var registerBytes: UInt32 = 2
  func registerByte(_ offset: UInt32) -> UInt8 { UInt8(40 + Int(offset)) }
  var frameCount: UInt16 = 2
  func frame(_ index: UInt16) -> UInt64 { UInt64(0x1000 + Int(index) * 0x20) }
}

private struct LargeRingCrashFixture: CrashSnapshot {
  var process: UInt64 = 77
  var thread: UInt64 = 88
  let runtimeCode: UInt32 = 0x8000_0012
  let crashCause: CrashReportCause = .exception
  let faultAddress: UInt64 = 0x1122_3344_5566_7788
  let retiredMemoryPage: UInt64 = 0
  let signingSource: UInt8 = 2
  let developerMode: UInt8 = 1
  let applicationIdentifierBytes: UInt16 = 128
  let developerTeamBytes: UInt16 = 128
  func applicationIdentifierByte(_ offset: UInt16) -> UInt8 { UInt8(truncatingIfNeeded: offset) }
  func developerTeamByte(_ offset: UInt16) -> UInt8 { UInt8(truncatingIfNeeded: offset &+ 1) }
  let registerBytes: UInt32 = 4096
  func registerByte(_ offset: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: offset &+ 2) }
  let frameCount: UInt16 = 256
  func frame(_ index: UInt16) -> UInt64 { 0x1000 + UInt64(index) * 16 }
}

/// Page-aligned crash-ring storage plus the noncopyable producer, hidden
/// behind class forwarding methods because test macros cannot capture a
/// noncopyable value.
private final class TestCrashReportRing {
  let storage: RingStorage
  let memory: CrashReportRingMemory
  private var producer: CrashReportRingProducer

  init?(capacity: UInt64 = CrashReportLayout.maxBytes) {
    guard let bytes = CrashReportRingLayout.regionBytes(capacity: capacity) else { return nil }
    let storage = RingStorage(bytes: bytes)
    guard let memory = CrashReportRingMemory(region: storage.buffer, capacity: capacity)
    else { return nil }
    self.storage = storage
    self.memory = memory
    producer = CrashReportRingProducer(memory: memory)
  }

  func publish(_ snapshot: some CrashSnapshot, cpu: UInt64 = 0) -> CrashReportRingWriteResult {
    producer.publish(snapshot: snapshot, cpu: cpu)
  }

  func publishDetailed(_ snapshot: some CrashSnapshot, cpu: UInt64 = 0) -> CrashReportRingWrite {
    producer.publishDetailed(snapshot: snapshot, cpu: cpu)
  }

  func producedBytes() -> UInt64 { producer.producedBytes }
}

private func crashRingBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func makeCrashRingScratch() -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(CrashReportLayout.maxBytes), alignment: 4096)
}

private func drainCrashReport(
  _ service: inout CrashReportServiceRing,
  scratch: UnsafeMutableRawBufferPointer,
  accept: Bool = true
) -> (result: CrashReportRingDrainResult, bytes: [UInt8]) {
  var bytes: [UInt8] = []
  let result = service.step(scratch: scratch) { length, byte in
    guard accept else { return false }
    bytes = (0..<length).map { byte($0) }
    return true
  }
  return (result, bytes)
}

@Test func crashReportRingStorageAndHeadersAreStrictlyCanonical() throws {
  for capacity in [0, 131_072, 262_145, 33_554_432] as [UInt64] {
    #expect(CrashReportRingLayout.regionBytes(capacity: capacity) == nil)
  }
  let capacity = CrashReportLayout.maxBytes
  let bytes = try #require(CrashReportRingLayout.regionBytes(capacity: capacity))
  #expect(bytes % 4096 == 0 && bytes >= 4096 + capacity)

  let storage = RingStorage(bytes: bytes * 2, fill: 0xEE)
  let short = UnsafeMutableRawBufferPointer(rebasing: storage.buffer[0..<Int(bytes) - 1])
  let skewed = UnsafeMutableRawBufferPointer(rebasing: storage.buffer[8...])
  #expect(CrashReportRingMemory(region: short, capacity: capacity) == nil)
  #expect(CrashReportRingMemory(region: skewed, capacity: capacity) == nil)

  _ = try #require(CrashReportRingMemory(region: storage.buffer, capacity: capacity))
  #expect(CrashReportRingView(mapping: storage.buffer) != nil)
  // Magic, version, reserved bits, capacity and the maximum report size are
  // self-describing transport evidence, not conventions a consumer may ignore.
  for offset in Array(0..<16) {
    let saved = storage.buffer[offset]
    storage.buffer[offset] = saved ^ 0x80
    #expect(CrashReportRingView(mapping: storage.buffer) == nil, "header byte \(offset)")
    storage.buffer[offset] = saved
  }
  #expect(CrashReportRingView(mapping: storage.buffer) != nil)
}

@Test func crashReportRingPublishesValidatesAndConsumesOneCompleteReport() throws {
  let box = try #require(TestCrashReportRing())
  let fixture = RingCrashFixture()
  let length = try #require(untruncatedCrashReportBytes(fixture))
  #expect(length == 106)
  #expect(box.publish(fixture) == .stored)

  let view = try #require(CrashReportRingView(mapping: box.storage.buffer))
  #expect(view.head() == length && view.tail() == 0 && view.lost == 0)
  guard var service = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical crash ring rejected")
    return
  }
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }

  let stalled = drainCrashReport(&service, scratch: scratch, accept: false)
  #expect(stalled.result == .backpressure && stalled.bytes.isEmpty)
  #expect(view.tail() == 0 && service.drain.consumed == 0)

  let drained = drainCrashReport(&service, scratch: scratch)
  #expect(drained.result == .progress && drained.bytes.count == Int(length))
  #expect(view.tail() == length && service.drain.consumed == length)
  let validation = try #require(validateCrashReport(length) { drained.bytes[Int($0)] })
  #expect(
    validation.process == 77 && validation.thread == 88
      && validation.runtimeCode == 0x8000_0012 && validation.truncated == false
      && validation.storedFrameCount == 2)
  #expect(drainCrashReport(&service, scratch: scratch).result == .empty)
}

@Test func crashReportRingTransportsReportsAcrossTheCircularBoundary() throws {
  let box = try #require(TestCrashReportRing())
  guard var service = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical crash ring rejected")
    return
  }
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  var fixture = RingCrashFixture()
  let length = try #require(untruncatedCrashReportBytes(fixture))
  let capacity = CrashReportLayout.maxBytes
  var crossed = false

  for index in 0..<2500 as Range<UInt64> {
    fixture.thread = 1000 + index
    let start = box.producedBytes() & (capacity - 1)
    if start + length > capacity { crossed = true }
    #expect(box.publish(fixture) == .stored)
    let drained = drainCrashReport(&service, scratch: scratch)
    #expect(drained.result == .progress)
    let validation = try #require(
      validateCrashReport(UInt64(drained.bytes.count)) { drained.bytes[Int($0)] })
    #expect(validation.thread == 1000 + index)
  }
  #expect(crossed)
  #expect(box.producedBytes() >= capacity)
}

@Test func aFullCrashReportRingLosesTheNewestReportAndRecoversAfterConsumption() throws {
  let box = try #require(TestCrashReportRing())
  let fixture = RingCrashFixture()
  var sawFull = false
  for _ in 0..<2600 {
    if box.publish(fixture) == .full {
      sawFull = true
      break
    }
  }
  #expect(sawFull)
  let view = try #require(CrashReportRingView(mapping: box.storage.buffer))
  #expect(view.lost == 1)

  // Counted full-ring transport loss is not evidence stored for the handler,
  // so it must neither clear nor hide the handler's sleep publication.
  view.announceWaiting()
  #expect(box.publishDetailed(fixture) == CrashReportRingWrite(.full))
  #expect(view.waiting)
  #expect(box.memory.takeWaiting())

  guard var service = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical crash ring rejected")
    return
  }
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  #expect(drainCrashReport(&service, scratch: scratch).result == .progress)
  #expect(box.publish(fixture) == .stored)
  #expect(view.lost == 1)
}

@Test func crashReportRingTransportsMemoryErrorCauseAndRetiredPageWhole() throws {
  let box = try #require(TestCrashReportRing())
  guard var service = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical crash ring rejected")
    return
  }
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  var fixture = RingCrashFixture()
  fixture.crashCause = .memoryError
  fixture.retiredMemoryPage = 0x0000_0003_4000_0000
  let length = try #require(untruncatedCrashReportBytes(fixture))
  #expect(box.publish(fixture) == .stored)

  let drained = drainCrashReport(&service, scratch: scratch)
  #expect(drained.result == .progress)
  #expect(UInt64(drained.bytes.count) == length)
  let validation = try #require(
    validateCrashReport(UInt64(drained.bytes.count)) { drained.bytes[Int($0)] })
  #expect(
    validation.cause == .memoryError
      && validation.retiredMemoryPage == 0x0000_0003_4000_0000
      && validation.thread == fixture.thread)
  #expect(drainCrashReport(&service, scratch: scratch).result == .empty)
}

@Test func invalidCrashSnapshotsAndMalformedRingBytesNeverBecomeServiceEvidence() throws {
  let box = try #require(TestCrashReportRing())
  var invalid = RingCrashFixture()
  invalid.process = 0
  #expect(untruncatedCrashReportBytes(invalid) == nil)
  #expect(box.publish(invalid) == .invalid)
  let view = try #require(CrashReportRingView(mapping: box.storage.buffer))
  #expect(view.head() == 0 && view.tail() == 0 && view.lost == 0)

  let fixture = RingCrashFixture()
  let length = try #require(untruncatedCrashReportBytes(fixture))
  #expect(box.publish(fixture) == .stored)
  // Corrupt committed evidence after publication. The drain revalidates the
  // exact shared bytes it copies and neither delivers nor skips the report.
  box.storage.buffer[Int(CrashReportRingLayout.reportsOffset + 20)] ^= 1
  guard var service = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical crash ring rejected")
    return
  }
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  var delivered = false
  #expect(
    service.step(scratch: scratch) { _, _ in
      delivered = true
      return true
    } == .invalid)
  #expect(!delivered && service.drain.consumed == 0 && view.tail() == 0)

  // A corrupt declared length cannot make the drain read outside published
  // unconsumed evidence either.
  box.storage.buffer[Int(CrashReportRingLayout.reportsOffset + 4)] = 0xff
  #expect(drainCrashReport(&service, scratch: scratch).result == .invalid)
  #expect(view.head() == length && view.tail() == 0)
}

@Test func crashReportServiceResumesAtThePublishedTail() throws {
  let box = try #require(TestCrashReportRing())
  var fixture = RingCrashFixture()
  fixture.thread = 1001
  #expect(box.publish(fixture) == .stored)
  fixture.thread = 1002
  #expect(box.publish(fixture) == .stored)
  guard var first = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("first service")
    return
  }
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  let firstDrain = drainCrashReport(&first, scratch: scratch)
  #expect(firstDrain.result == .progress)
  #expect(validateCrashReport(UInt64(firstDrain.bytes.count), { firstDrain.bytes[Int($0)] })?.thread == 1001)

  guard var replacement = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("replacement service")
    return
  }
  let second = drainCrashReport(&replacement, scratch: scratch)
  #expect(second.result == .progress)
  let validation = try #require(
    validateCrashReport(UInt64(second.bytes.count)) { second.bytes[Int($0)] })
  #expect(validation.thread == 1002)
  #expect(drainCrashReport(&replacement, scratch: scratch).result == .empty)
}

@Test func crashReportRingStoredPublicationConsumesWaitingExactlyOnce() throws {
  let box = try #require(TestCrashReportRing())
  let view = try #require(CrashReportRingView(mapping: box.storage.buffer))
  #expect(!view.waiting && !box.memory.takeWaiting())
  view.announceWaiting()
  #expect(view.waiting)

  let first = box.publishDetailed(RingCrashFixture())
  #expect(first == CrashReportRingWrite(.stored, wakeReader: true))
  #expect(!view.waiting && !box.memory.takeWaiting())

  // Only the publication that observes the waiter consumes it. Ordinary
  // stored reports do not manufacture additional wake work.
  let second = box.publishDetailed(RingCrashFixture())
  #expect(second == CrashReportRingWrite(.stored, wakeReader: false))

  // Invalid exception evidence is not transport loss and must not consume a
  // waiter: consuming it here would let the handler sleep through the next
  // valid report.
  view.announceWaiting()
  var invalid = RingCrashFixture()
  invalid.process = 0
  let refused = box.publishDetailed(invalid)
  #expect(refused == CrashReportRingWrite(.invalid))
  #expect(view.waiting)
  let third = box.publishDetailed(RingCrashFixture())
  #expect(third == CrashReportRingWrite(.stored, wakeReader: true))
  #expect(!view.waiting)
}

/// Scale behavior and benchmark for crash-report transport. The operation is
/// one write, validation, copy, validation and tail publication of a complete
/// largest-shape report; it must not scan or become slower because thousands
/// of earlier reports have already passed through the ring.
@Test func crashReportRingTransportCostDoesNotGrowWithHistory() throws {
  let box = try #require(TestCrashReportRing())
  guard var service = CrashReportServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical crash ring rejected")
    return
  }
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  var fixture = LargeRingCrashFixture()
  let length = try #require(untruncatedCrashReportBytes(fixture))
  #expect(length == 6481)
  let batch = 150
  var times: [UInt64] = []
  var transported: UInt64 = 0

  for round in 0..<6 {
    let start = crashRingBenchmarkNanoseconds()
    for index in 0..<batch {
      fixture.thread = UInt64(round * batch + index + 1)
      #expect(box.publish(fixture) == .stored)
      let drained = drainCrashReport(&service, scratch: scratch)
      #expect(drained.result == .progress)
      #expect(
        validateCrashReport(UInt64(drained.bytes.count), { drained.bytes[Int($0)] })?.thread
          == fixture.thread)
      transported += 1
    }
    times.append(crashRingBenchmarkNanoseconds() - start)
  }
  #expect(transported == UInt64(batch * 6))
  #expect(box.producedBytes() == length * transported)
  guard let first = times.prefix(2).min(), let last = times.suffix(2).min(), let final = times.last
  else { return }
  print("crash-report ring transport: \(Double(final) / Double(batch)) ns/report in final batch")
  print("crash-report ring transport batch times (ns per \(batch)): \(times)")
  #expect(last <= first * 5 + 2_000_000)
}

@Test func crashReportHandlerRingRequiresFixedMaximumReportScratch() throws {
  let box = try #require(TestCrashReportRing())
  let short = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(CrashReportLayout.maxBytes) - 1, alignment: 4096)
  defer { short.deallocate() }
  let rejected = CrashReportHandlerRing(mapping: box.storage.buffer, scratch: short) == nil
  #expect(rejected)

  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  guard var handler = CrashReportHandlerRing(mapping: box.storage.buffer, scratch: scratch)
  else {
    Issue.record("canonical crash handler ring rejected")
    return
  }
  let initialConsumed = handler.consumed
  let initialLost = handler.lost
  let initialExportedLoss = handler.exportedLoss
  #expect(initialConsumed == 0 && initialLost == 0 && initialExportedLoss == 0)
  #expect(
    handler.step(loss: { _ in true }, report: { _, _ in true }) == .empty)
  handler.announceWaiting()
  let waiting = handler.waiting
  #expect(waiting)
}

@Test func crashReportHandlerExportsLossBeforeReportsWithExactBackpressure() throws {
  let box = try #require(TestCrashReportRing())
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  guard var handler = CrashReportHandlerRing(mapping: box.storage.buffer, scratch: scratch)
  else {
    Issue.record("canonical crash handler ring rejected")
    return
  }
  box.memory.countLost()
  #expect(box.publish(RingCrashFixture()) == .stored)

  var lossCalls = 0
  var reportCalls = 0
  var lossCountWasOne = true
  var reportIdentityMatched = false
  #expect(
    handler.step(
      loss: { count in
        lossCalls += 1
        lossCountWasOne = count == 1
        return false
      },
      report: { _, _ in
        reportCalls += 1
        return true
      }) == .backpressure)
  #expect(lossCalls == 1 && reportCalls == 0 && lossCountWasOne)
  let refusedExportedLoss = handler.exportedLoss
  let refusedConsumed = handler.consumed
  #expect(refusedExportedLoss == 0 && refusedConsumed == 0)

  #expect(
    handler.step(
      loss: { count in
        lossCalls += 1
        lossCountWasOne = lossCountWasOne && count == 1
        return true
      },
      report: { _, _ in
        reportCalls += 1
        return true
      }) == .loss)
  #expect(lossCalls == 2 && reportCalls == 0 && lossCountWasOne)
  let acceptedExportedLoss = handler.exportedLoss
  let acceptedConsumed = handler.consumed
  #expect(acceptedExportedLoss == 1 && acceptedConsumed == 0)

  #expect(
    handler.step(
      loss: { _ in
        Issue.record("already exported loss repeated")
        return true
      },
      report: { validation, _ in
        reportCalls += 1
        reportIdentityMatched = validation.process == 77 && validation.thread == 88
        return true
      }) == .report)
  #expect(reportCalls == 1 && reportIdentityMatched)
  let length = try #require(untruncatedCrashReportBytes(RingCrashFixture()))
  let finalConsumed = handler.consumed
  #expect(finalConsumed == length)
  #expect(
    handler.step(loss: { _ in true }, report: { _, _ in true }) == .empty)
}

@Test func crashReportHandlerReceivesStructuredEvidenceAndStableBytes() throws {
  let box = try #require(TestCrashReportRing())
  let fixture = RingCrashFixture()
  let length = try #require(untruncatedCrashReportBytes(fixture))
  #expect(box.publish(fixture) == .stored)
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  guard var handler = CrashReportHandlerRing(mapping: box.storage.buffer, scratch: scratch)
  else {
    Issue.record("canonical crash handler ring rejected")
    return
  }

  var seen: CrashReportValidation?
  var application: [UInt8] = []
  var team: [UInt8] = []
  var registers: [UInt8] = []
  var frames: [UInt64] = []
  var firstByte: UInt8 = 0
  var lastByte: UInt8 = 0
  #expect(
    handler.step(loss: { _ in true }, report: { validation, byte in
      seen = validation
      // The drain copied the report before this callback. Corrupting the
      // shared first byte now must not change the scratch accessor.
      box.storage.buffer.baseAddress?.storeBytes(
        of: 0, toByteOffset: Int(CrashReportRingLayout.reportsOffset), as: UInt8.self)
      firstByte = byte(0)
      lastByte = byte(validation.length - 1)
      application = (0..<validation.applicationBytes).compactMap {
        crashReportApplicationByte(validation, $0, byte)
      }
      team = (0..<validation.teamBytes).compactMap {
        crashReportTeamByte(validation, $0, byte)
      }
      registers = (0..<validation.registerBytes).compactMap {
        crashReportRegisterByte(validation, $0, byte)
      }
      frames = (0..<validation.storedFrameCount).compactMap {
        crashReportFrame(validation, $0, byte)
      }
      return true
    }) == .report)
  let validation = try #require(seen)
  #expect(validation.length == length)
  #expect(validation.runtimeCode == fixture.runtimeCode)
  #expect(validation.faultAddress == fixture.faultAddress)
  #expect(validation.signingSource == fixture.signingSource && validation.developerMode)
  #expect(application == [97, 98, 99, 100])
  #expect(team == [120, 121, 122])
  #expect(registers == [40, 41])
  #expect(frames == [0x1000, 0x1020])
  // A complete canonical report starts committed and ends in the frame
  // section; the accessor is the stable scratch copy, not shared memory.
  #expect(firstByte == CrashReportLayout.committed && lastByte == 0)
  #expect(crashReportFrame(validation, validation.storedFrameCount) { _ in 0 } == nil)
}

@Test func crashReportHandlerBackpressureRetriesTheIdenticalValidatedReport() throws {
  let box = try #require(TestCrashReportRing())
  let fixture = RingCrashFixture()
  #expect(box.publish(fixture) == .stored)
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  guard var handler = CrashReportHandlerRing(mapping: box.storage.buffer, scratch: scratch)
  else {
    Issue.record("canonical crash handler ring rejected")
    return
  }
  let view = try #require(CrashReportRingView(mapping: box.storage.buffer))

  var calls = 0
  #expect(
    handler.step(loss: { _ in true }, report: { _, _ in
      calls += 1
      return false
    }) == .backpressure)
  let refusedConsumedOnce = handler.consumed
  #expect(calls == 1 && refusedConsumedOnce == 0 && view.tail() == 0)

  var first: CrashReportValidation?
  var second: CrashReportValidation?
  var firstFrame: UInt64?
  var secondFrame: UInt64?
  #expect(
    handler.step(loss: { _ in true }, report: { validation, byte in
      first = validation
      firstFrame = crashReportFrame(validation, 0, byte)
      return false
    }) == .backpressure)
  #expect(
    handler.step(loss: { _ in true }, report: { validation, byte in
      second = validation
      secondFrame = crashReportFrame(validation, 0, byte)
      return true
    }) == .report)
  #expect(first != nil && first == second)
  #expect(firstFrame != nil && firstFrame == secondFrame)
  let length = try #require(untruncatedCrashReportBytes(fixture))
  let consumed = handler.consumed
  #expect(consumed == length && view.tail() == length)
}

@Test func crashReportHandlerRejectsRegressingLossEvidence() throws {
  let box = try #require(TestCrashReportRing())
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  guard var handler = CrashReportHandlerRing(mapping: box.storage.buffer, scratch: scratch)
  else {
    Issue.record("canonical crash handler ring rejected")
    return
  }
  box.memory.countLost()
  #expect(handler.step(loss: { _ in true }, report: { _, _ in true }) == .loss)
  let exportedLoss = handler.exportedLoss
  #expect(exportedLoss == 1)
  let base = try #require(box.storage.buffer.baseAddress)
  ringWord(base, CrashReportRingLayout.lostOffset).pointee.store(0, ordering: .releasing)
  #expect(handler.step(loss: { _ in true }, report: { _, _ in true }) == .invalid)
}

/// Scale benchmark for the canonical crash-handler pump. Each iteration does
/// one copy and one structured validation of a maximum-shape report through
/// fixed scratch; thousands of earlier reports must not add scan or table
/// cost to the next step.
@Test func crashReportHandlerPumpCostDoesNotGrowWithHistory() throws {
  let box = try #require(TestCrashReportRing())
  let scratch = makeCrashRingScratch()
  defer { scratch.deallocate() }
  guard var handler = CrashReportHandlerRing(mapping: box.storage.buffer, scratch: scratch)
  else {
    Issue.record("canonical crash handler ring rejected")
    return
  }
  var fixture = LargeRingCrashFixture()
  let batch = 80
  var times: [UInt64] = []
  for round in 0..<5 {
    let start = crashRingBenchmarkNanoseconds()
    for index in 0..<batch {
      fixture.thread = UInt64(round * batch + index + 1)
      #expect(box.publish(fixture) == .stored)
      var accepted = false
      #expect(
        handler.step(loss: { _ in true }, report: { validation, _ in
          accepted = validation.thread == fixture.thread
          return true
        }) == .report)
      #expect(accepted)
    }
    times.append(crashRingBenchmarkNanoseconds() - start)
  }
  guard let first = times.prefix(2).min(), let last = times.suffix(2).min(), let final = times.last
  else { return }
  print("crash-report handler pump: \(Double(final) / Double(batch)) ns/report in final batch")
  print("crash-report handler pump batch times (ns per \(batch)): \(times)")
  #expect(last <= first * 5 + 2_000_000)
}
