import TarwinSyscall
import Testing

@testable import TarwinTrace

/// Page-aligned sample-ring storage plus the noncopyable producer, hidden
/// behind class forwarding methods because test macros cannot capture a
/// noncopyable value.
private final class TestSampleRing {
  let storage: RingStorage
  let memory: PerformanceSampleRingMemory
  private var producer: PerformanceSampleRingProducer

  init?(capacity: UInt64) {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity) else {
      return nil
    }
    let storage = RingStorage(bytes: bytes)
    guard let memory = PerformanceSampleRingMemory(region: storage.buffer, capacity: capacity)
    else { return nil }
    self.storage = storage
    self.memory = memory
    producer = PerformanceSampleRingProducer(memory: memory)
  }

  func publishDetailed(
    cpu: UInt64 = 0, length: UInt64, bytes: [UInt8]
  ) -> PerformanceSampleRingWrite {
    producer.publishRecordDetailed(cpu: cpu, length: length) { bytes[Int($0)] }
  }

  func publish(
    cpu: UInt64 = 0, length: UInt64, bytes: [UInt8]
  ) -> PerformanceSampleRingWriteResult {
    publishDetailed(cpu: cpu, length: length, bytes: bytes).result
  }

  func publishSessionSampleDetailed(
    _ session: borrowing PerformanceSession,
    scratch: UnsafeMutableRawBufferPointer,
    monotonicNanos: UInt64,
    target: UInt64,
    firstFrame: UInt64
  ) -> PerformanceSampleRingWrite {
    producer.publishSessionSampleDetailed(
      session, caller: 7, monotonicNanos: monotonicNanos, target: target,
      targetInScope: { scope, sessionTarget, sampleTarget in
        scope == .thread && sessionTarget == sampleTarget
      }, backend: .framePointer,
      capabilities: PerformanceSamplingCapabilities(framePointer: true),
      firstFrame: firstFrame,
      frameStep: { $0 == firstFrame ? (0, 0xAA00 + $0) : nil },
      shadowPC: { _ in nil }, scratch: scratch, cpu: 0)
  }

  func publishSessionSample(
    _ session: borrowing PerformanceSession,
    scratch: UnsafeMutableRawBufferPointer,
    monotonicNanos: UInt64,
    target: UInt64,
    firstFrame: UInt64
  ) -> PerformanceSampleRingWriteResult {
    publishSessionSampleDetailed(
      session, scratch: scratch, monotonicNanos: monotonicNanos, target: target,
      firstFrame: firstFrame).result
  }

  func producedBytes() -> UInt64 { producer.producedBytes }
}

private func sampleBytes(
  time: UInt64, target: UInt64, frames: [UInt64], shadows: [UInt64] = []
) -> (bytes: [UInt8], length: UInt64)? {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  var frameIndex = 0
  let length = writePerformanceSample(
    time, target, backend: .framePointer, firstFrame: 1,
    frameStep: { _ in
      guard frameIndex < frames.count else { return nil }
      let pc = frames[frameIndex]
      frameIndex += 1
      return (next: frameIndex < frames.count ? 1 : 0, pc: pc)
    },
    shadowPC: { index in index < shadows.count ? shadows[Int(index)] : nil },
    capacity: UInt64(bytes.count),
    write: {
      bytes[Int($0)] = $1
      return true
    })
  guard length != 0 else { return nil }
  return (bytes, length)
}

private func drainSnapshot(
  _ service: inout PerformanceSampleServiceRing, accept: Bool = true
) -> (result: PerformanceSampleDrainResult, bytes: [UInt8]) {
  var snapshot: [UInt8] = []
  let result = service.step { length, byte in
    guard accept else { return false }
    snapshot = (0..<length).map { byte($0) }
    return true
  }
  return (result, snapshot)
}

@Test func sampleRingTransportsTightlyPackedVariableRecordsAcrossTheCircularBoundary() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical sample ring rejected")
    return
  }
  var crossed = false
  for index in 0..<520 as Range<UInt64> {
    let frames = [0x1000 + index * 16, 0x2000 + index * 16, 0x3000 + index * 16]
    let sample = try #require(
      sampleBytes(time: 1_000 + index, target: 44, frames: frames, shadows: [0x5000 + index]))
    #expect(sample.length == 56)
    let start = box.producedBytes() & 4095
    if start + sample.length > 4096 { crossed = true }
    #expect(box.publish(length: sample.length, bytes: sample.bytes) == .stored)
    let drained = drainSnapshot(&service)
    #expect(drained.result == .progress)
    #expect(drained.bytes.count == Int(sample.length))
    #expect(drained.bytes == Array(sample.bytes.prefix(Int(sample.length))))
    let parsed = try #require(parsePerformanceSample(sample.length) { drained.bytes[Int($0)] })
    #expect(parsed.monotonicNanos == 1_000 + index && parsed.target == 44)
  }
  #expect(crossed)
  #expect(box.producedBytes() >= 4096)
}

@Test func aFullSampleRingLosesTheNewestSampleAndRecoversAfterOwnerConsumption() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  let frames = (0..<128).map { UInt64(0x1000 + $0 * 16) }
  let shadows = (0..<128).map { UInt64(0x80_0000 + $0 * 16) }
  let first = try #require(sampleBytes(time: 10, target: 44, frames: frames, shadows: shadows))
  let second = try #require(sampleBytes(time: 11, target: 44, frames: frames, shadows: shadows))
  #expect(first.length == PerformanceSampleLayout.recordBytes)
  #expect(box.publish(length: first.length, bytes: first.bytes) == .stored)
  #expect(box.publish(length: second.length, bytes: second.bytes) == .full)
  let view = try #require(PerformanceSampleRingView(mapping: box.storage.buffer))
  #expect(view.head() == first.length && view.lost == 1)

  guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical sample ring rejected")
    return
  }
  let drained = drainSnapshot(&service)
  #expect(drained.result == .progress && drained.bytes.count == Int(first.length))
  #expect(view.tail() == first.length)
  #expect(box.publish(length: second.length, bytes: second.bytes) == .stored)
  let next = drainSnapshot(&service)
  #expect(next.result == .progress)
  let parsed = try #require(parsePerformanceSample(second.length) { next.bytes[Int($0)] })
  #expect(parsed.monotonicNanos == 11)
}

@Test func sampleBackpressureRetriesTheSameRecordBeforeTheSharedTailMoves() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  let sample = try #require(sampleBytes(time: 90, target: 44, frames: [0x1000, 0x2000]))
  #expect(box.publish(length: sample.length, bytes: sample.bytes) == .stored)
  guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical sample ring rejected")
    return
  }
  let view = try #require(PerformanceSampleRingView(mapping: box.storage.buffer))
  let stalled = drainSnapshot(&service, accept: false)
  #expect(stalled.result == .backpressure && stalled.bytes.isEmpty)
  #expect(view.tail() == 0 && service.drain.consumed == 0)

  let accepted = drainSnapshot(&service)
  #expect(accepted.result == .progress)
  #expect(accepted.bytes == Array(sample.bytes.prefix(Int(sample.length))))
  #expect(view.tail() == sample.length && service.drain.consumed == sample.length)
  #expect(drainSnapshot(&service).result == .empty)
}

@Test func aMalformedInputRecordNeverReachesThePublishedRingOrCountsAsLoss() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  let good = try #require(sampleBytes(time: 90, target: 44, frames: [0x1000]))
  var damaged = good.bytes
  damaged[2] = 1
  #expect(box.publish(length: good.length, bytes: damaged) == .invalid)
  let view = try #require(PerformanceSampleRingView(mapping: box.storage.buffer))
  #expect(view.head() == 0 && view.tail() == 0 && view.lost == 0)
  #expect(box.publish(length: good.length, bytes: good.bytes) == .stored)
  guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical sample ring rejected")
    return
  }
  let drained = drainSnapshot(&service)
  #expect(drained.result == .progress)
  #expect(drained.bytes == Array(good.bytes.prefix(Int(good.length))))
}

@Test func malformedSharedSampleBytesAreNeitherExportedNorSkipped() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  let sample = try #require(sampleBytes(time: 90, target: 44, frames: [0x1000]))
  #expect(box.publish(length: sample.length, bytes: sample.bytes) == .stored)
  // Corrupt a reserved header byte after publication. The drain must reject
  // the shared evidence itself, not trust the producer's earlier validation.
  box.storage.buffer[Int(PerformanceSampleRingLayout.recordsOffset + 2)] = 1
  guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical sample ring rejected")
    return
  }
  var delivered = false
  #expect(
    service.step { _, _ in
      delivered = true
      return true
    } == .invalid)
  #expect(!delivered && service.drain.consumed == 0)
}

@Test func sessionOverflowSerializationRejectsOutOfScopeSamplesBeforeTouchingTheRing() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  guard
    var session = createPerformanceSession(
      TarwinCall.performanceSessionCreate, .thread, 40, 7, 7, false)
  else {
    Issue.record("creation")
    return
  }
  let scratch = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(PerformanceSampleLayout.recordBytes), alignment: 16)
  defer { scratch.deallocate() }
  let view = try #require(PerformanceSampleRingView(mapping: box.storage.buffer))
  #expect(
    box.publishSessionSample(
      session, scratch: scratch, monotonicNanos: 1, target: 40, firstFrame: 0x100) == .noSample)
  #expect(session.start(caller: 7) { $0 + 1 })
  #expect(
    box.publishSessionSample(
      session, scratch: scratch, monotonicNanos: 2, target: 41, firstFrame: 0x100) == .noSample)
  #expect(view.head() == 0 && view.lost == 0)
  #expect(
    box.publishSessionSample(
      session, scratch: scratch, monotonicNanos: 3, target: 40, firstFrame: 0x100) == .stored)
  guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical sample ring rejected")
    return
  }
  let drained = drainSnapshot(&service)
  #expect(drained.result == .progress)
  let parsed = try #require(parsePerformanceSample(UInt64(drained.bytes.count)) { drained.bytes[Int($0)] })
  #expect(parsed.monotonicNanos == 3 && parsed.target == 40 && parsed.frameCount == 1)
}

@Test func sampleRingWaitingPublicationIsExplicitAndExactlyOnce() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  let view = try #require(PerformanceSampleRingView(mapping: box.storage.buffer))
  let sample = try #require(sampleBytes(time: 100, target: 44, frames: [0x1000]))
  var damaged = sample.bytes
  damaged[2] = 1

  #expect(!view.waiting)
  let first = box.publishDetailed(length: sample.length, bytes: sample.bytes)
  #expect(first.result == .stored && !first.wakeReader && !view.waiting)

  view.announceWaiting()
  #expect(view.waiting)
  let invalid = box.publishDetailed(length: sample.length, bytes: damaged)
  #expect(invalid.result == .invalid && !invalid.wakeReader && view.waiting)

  let waking = box.publishDetailed(length: sample.length, bytes: sample.bytes)
  #expect(waking.result == .stored && waking.wakeReader && !view.waiting)
  let second = box.publishDetailed(length: sample.length, bytes: sample.bytes)
  #expect(second.result == .stored && !second.wakeReader && !view.waiting)
  #expect(view.lost == 0)

  guard let service = PerformanceSampleServiceRing(mapping: box.storage.buffer) else {
    Issue.record("canonical sample ring rejected")
    return
  }
  service.announceWaiting()
  #expect(service.waiting && view.waiting)
  let throughService = box.publishDetailed(length: sample.length, bytes: sample.bytes)
  #expect(throughService.result == .stored && throughService.wakeReader)
  #expect(!service.waiting && !view.waiting)
}

@Test func sessionSampleAdmissionFailureNeverConsumesTheWaitingReader() throws {
  let box = try #require(TestSampleRing(capacity: 4096))
  guard
    var session = createPerformanceSession(
      TarwinCall.performanceSessionCreate, .thread, 40, 7, 7, false)
  else {
    Issue.record("creation")
    return
  }
  let scratch = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(PerformanceSampleLayout.recordBytes), alignment: 16)
  defer { scratch.deallocate() }
  let view = try #require(PerformanceSampleRingView(mapping: box.storage.buffer))
  view.announceWaiting()

  let inactive = box.publishSessionSampleDetailed(
    session, scratch: scratch, monotonicNanos: 1, target: 40, firstFrame: 0x100)
  #expect(inactive.result == .noSample && !inactive.wakeReader && view.waiting)
  #expect(session.start(caller: 7) { $0 + 1 })
  let outside = box.publishSessionSampleDetailed(
    session, scratch: scratch, monotonicNanos: 2, target: 41, firstFrame: 0x100)
  #expect(outside.result == .noSample && !outside.wakeReader && view.waiting)

  let stored = box.publishSessionSampleDetailed(
    session, scratch: scratch, monotonicNanos: 3, target: 40, firstFrame: 0x100)
  #expect(stored.result == .stored && stored.wakeReader && !view.waiting)
}

@Test func sampleRingStorageAndHeadersAreStrictlyCanonical() throws {
  let bytes = try #require(PerformanceSampleRingLayout.regionBytes(capacity: 4096))
  let storage = RingStorage(bytes: bytes * 2, fill: 0xEE)
  let short = UnsafeMutableRawBufferPointer(rebasing: storage.buffer[0..<Int(bytes) - 1])
  let skewed = UnsafeMutableRawBufferPointer(rebasing: storage.buffer[8...])
  #expect(PerformanceSampleRingMemory(region: short, capacity: 4096) == nil)
  #expect(PerformanceSampleRingMemory(region: skewed, capacity: 4096) == nil)
  for capacity in [0, 2048, 4097, 131_072] as [UInt64] {
    #expect(PerformanceSampleRingLayout.regionBytes(capacity: capacity) == nil)
    #expect(PerformanceSampleRingMemory(region: storage.buffer, capacity: capacity) == nil)
  }

  _ = try #require(PerformanceSampleRingMemory(region: storage.buffer, capacity: 4096))
  #expect(PerformanceSampleRingView(mapping: storage.buffer) != nil)
  // Magic, version, maximum record size, capacity and the upper zero word are
  // each self-describing transport evidence, not conventions a consumer may
  // ignore.
  for offset in Array(0..<16) {
    let saved = storage.buffer[offset]
    storage.buffer[offset] = saved ^ 0x80
    #expect(PerformanceSampleRingView(mapping: storage.buffer) == nil, "header byte \(offset)")
    storage.buffer[offset] = saved
  }
  #expect(PerformanceSampleRingView(mapping: storage.buffer) != nil)
}
