import TarwinTrace
import Testing

@testable import PerfettoExport

private func makeSample(
  time: UInt64 = 100, target: UInt64 = 44,
  backend: PerformanceSampleBackend = .intelPEBS,
  frames: [UInt64] = [0x1000, 0x1200, 0x1400], shadows: [UInt64] = [0x2200]
) -> (bytes: [UInt8], length: UInt64)? {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  var frameIndex = 0
  let length = writePerformanceSample(
    time, target, backend: backend, firstFrame: 1,
    frameStep: { _ in
      guard frameIndex < frames.count else { return nil }
      let pc = frames[frameIndex]
      frameIndex += 1
      return (next: frameIndex < frames.count ? 1 : 0, pc: pc)
    },
    shadowPC: { index in
      index < shadows.count ? shadows[Int(index)] : nil
    },
    capacity: UInt64(bytes.count),
    write: {
      bytes[Int($0)] = $1
      return true
    })
  guard length != 0 else { return nil }
  return (bytes, length)
}

private func exportedSamplePacket(
  track: UInt64, sample: (bytes: [UInt8], length: UInt64)
) -> [UInt8]? {
  perfettoPerformanceSamplePacket(
    track: track, length: sample.length, byte: { sample.bytes[Int($0)] }
  )?.packet
}

@Test func performanceSampleExportPreservesValidatedChainEvidence() throws {
  let sample = try #require(makeSample())
  let parsed = try #require(
    perfettoPerformanceSamplePacket(
      track: 77, length: sample.length, byte: { sample.bytes[Int($0)] }))
  #expect(parsed.header.monotonicNanos == 100)
  #expect(parsed.header.target == 44)
  #expect(parsed.header.backend == .intelPEBS)
  #expect(parsed.header.frameCount == 3)
  #expect(parsed.header.shadowCount == 1)

  let expected = perfettoEvent(
    77, 100, .instant, "tessera.kernel.performance", "performance sample", 0,
    annotations: [
      ("target", 44),
      ("backend", UInt64(PerformanceSampleBackend.intelPEBS.rawValue)),
      ("frame count", 3),
      ("shadow count", 1),
    ],
    textAnnotations: [
      ("frame pcs", "0x1000 0x1200 0x1400"),
      ("shadow pcs", "0x2200"),
    ])
  #expect(parsed.packet == expected)
}

@Test func performanceSampleExportRejectsMalformedEvidenceBeforeOutput() throws {
  let sample = try #require(makeSample())
  var output: [[UInt8]] = []
  #expect(
    perfettoPerformanceSamplePacket(track: 0, length: sample.length, byte: { sample.bytes[Int($0)] })
      == nil)
  var damaged = sample.bytes
  damaged[2] = 1
  #expect(
    perfettoPerformanceSamplePacket(track: 9, length: sample.length, byte: { damaged[Int($0)] })
      == nil)
  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 2))
  guard var series = PerfettoPerformanceSampleSeries(allocator: &allocator, label: "session")
  else {
    Issue.record("sample series allocation failed")
    return
  }
  #expect(series.step(length: sample.length, byte: { damaged[Int($0)] }, sink: {
    output.append($0)
    return true
  }) == .invalid)
  #expect(output.isEmpty)
}

@Test func performanceSampleSeriesBackpressureRetriesWithoutRepeatingDeclaration() throws {
  let sample = try #require(makeSample())
  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 2))
  guard var series = PerfettoPerformanceSampleSeries(allocator: &allocator, label: "session")
  else {
    Issue.record("sample series allocation failed")
    return
  }
  var accepted: [[UInt8]] = []
  let answers = [false, true, false, true]
  var answer = 0

  #expect(
    series.step(length: sample.length, byte: { sample.bytes[Int($0)] }, sink: { packet in
      defer { answer += 1 }
      if answers[answer] { accepted.append(packet) }
      return answers[answer]
    }) == .backpressure)
  #expect(accepted.isEmpty && !series.declared)

  answer = 1
  #expect(
    series.step(length: sample.length, byte: { sample.bytes[Int($0)] }, sink: { packet in
      defer { answer += 1 }
      if answers[answer] { accepted.append(packet) }
      return answers[answer]
    }) == .backpressure)
  #expect(accepted == [series.declaration.packet] && series.declared)

  #expect(
    series.step(length: sample.length, byte: { sample.bytes[Int($0)] }, sink: { packet in
      accepted.append(packet)
      return true
    }) == .progress)
  #expect(accepted.count == 2)
  #expect(accepted[0] == series.declaration.packet)
  #expect(accepted[1] == exportedSamplePacket(track: series.track, sample: sample))
  #expect(series.lastTime == 100)
}

@Test func performanceSampleSeriesRejectsTimestampRegressionOnItsTrack() throws {
  let first = try #require(makeSample(time: 200))
  let second = try #require(makeSample(time: 199))
  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 2))
  guard var series = PerfettoPerformanceSampleSeries(allocator: &allocator, label: "session")
  else {
    Issue.record("sample series allocation failed")
    return
  }
  #expect(series.step(length: first.length, byte: { first.bytes[Int($0)] }, sink: { _ in true }) == .progress)
  var output: [[UInt8]] = []
  #expect(series.step(length: second.length, byte: { second.bytes[Int($0)] }, sink: {
    output.append($0)
    return true
  }) == .invalid)
  #expect(output.isEmpty && series.lastTime == 200)
}

/// Page-aligned canonical sample-ring storage and its noncopyable producer,
/// hidden behind class forwarding methods for test-macro capture rules.
private final class ExportTestSampleRing {
  let buffer: UnsafeMutableRawBufferPointer
  private var producer: PerformanceSampleRingProducer

  init?(capacity: UInt64 = 4096) {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity) else {
      return nil
    }
    buffer = .allocate(byteCount: Int(bytes), alignment: 4096)
    buffer.initializeMemory(as: UInt8.self, repeating: 0xA5)
    guard let memory = PerformanceSampleRingMemory(region: buffer, capacity: capacity)
    else {
      buffer.deallocate()
      return nil
    }
    producer = PerformanceSampleRingProducer(memory: memory)
  }

  deinit { buffer.deallocate() }

  func publish(_ sample: (bytes: [UInt8], length: UInt64)) -> PerformanceSampleRingWriteResult {
    producer.publishRecord(cpu: 0, length: sample.length) { sample.bytes[Int($0)] }
  }
}

@Test func performanceSampleRingExportJoinsTransportDeliveryToTheSampleSeries() throws {
  let ring = try #require(ExportTestSampleRing())
  let sample = try #require(makeSample(time: 100, target: 44))
  #expect(ring.publish(sample) == .stored)
  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 2))
  guard
    var exported = PerfettoPerformanceSampleRing(
      mapping: ring.buffer, allocator: &allocator, label: "session")
  else {
    Issue.record("sample ring export allocation failed")
    return
  }
  var output: [[UInt8]] = []
  #expect(
    exported.step(sink: {
      output.append($0)
      return true
    }) == .progress)
  #expect(output.count == 2)
  #expect(output[1] == exportedSamplePacket(track: exported.track, sample: sample))
  #expect(exported.consumed == sample.length)
  #expect(exported.step(sink: { _ in true }) == .empty)
}

@Test func performanceSampleRingExportBackpressureLeavesSharedEvidenceUnconsumed() throws {
  let ring = try #require(ExportTestSampleRing())
  let sample = try #require(makeSample(time: 100, target: 44))
  #expect(ring.publish(sample) == .stored)
  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 2))
  guard
    var exported = PerfettoPerformanceSampleRing(
      mapping: ring.buffer, allocator: &allocator, label: "session")
  else {
    Issue.record("sample ring export allocation failed")
    return
  }
  #expect(exported.step(sink: { _ in false }) == .backpressure)
  #expect(exported.consumed == 0)
  var packets = 0
  #expect(
    exported.step(sink: { _ in
      packets += 1
      return true
    }) == .progress)
  #expect(packets == 2 && exported.consumed == sample.length)
}

@Test func performanceSampleRingExportRejectsSharedMutationInsteadOfSkippingIt() throws {
  let ring = try #require(ExportTestSampleRing())
  let sample = try #require(makeSample(time: 100, target: 44))
  #expect(ring.publish(sample) == .stored)
  // Damage one frame PC in shared memory after publication. The transport
  // copy and full validation must reject it before export output exists.
  ring.buffer[Int(PerformanceSampleRingLayout.recordsOffset + 24)] = 0
  ring.buffer[Int(PerformanceSampleRingLayout.recordsOffset + 25)] = 0
  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 2))
  guard
    var exported = PerfettoPerformanceSampleRing(
      mapping: ring.buffer, allocator: &allocator, label: "session")
  else {
    Issue.record("sample ring export allocation failed")
    return
  }
  var output: [[UInt8]] = []
  #expect(
    exported.step(sink: {
      output.append($0)
      return true
    }) == .invalid)
  #expect(output.isEmpty && exported.consumed == 0)
}

@Test func performanceSampleRingExportReportsFullRingLossBeforeStoredEvidence() throws {
  let ring = try #require(ExportTestSampleRing(capacity: 4096))
  let frames = (0..<128).map { UInt64(0x1000 + $0 * 0x10) }
  let shadows = (0..<128).map { UInt64(0x8200 + $0 * 0x10) }
  let sample = try #require(makeSample(time: 100, target: 44, frames: frames, shadows: shadows))
  #expect(sample.length == PerformanceSampleLayout.recordBytes)
  #expect(ring.publish(sample) == .stored)
  #expect(ring.publish(sample) == .full)

  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 2))
  guard
    var exported = PerfettoPerformanceSampleRing(
      mapping: ring.buffer, allocator: &allocator, label: "session")
  else {
    Issue.record("sample ring export allocation failed")
    return
  }

  // The loss is output evidence of its own. Refusing it leaves both that
  // marker and the stored sample unconsumed; accepting it does not move the
  // sample ring's byte tail and is not repeated on the following step.
  #expect(exported.step(sink: { _ in false }) == .backpressure)
  #expect(exported.consumed == 0)
  var markers: [[UInt8]] = []
  #expect(
    exported.step(sink: {
      markers.append($0)
      return true
    }) == .progress)
  #expect(markers == [perfettoLossMarker()])
  #expect(exported.consumed == 0)

  var output: [[UInt8]] = []
  #expect(
    exported.step(sink: {
      output.append($0)
      return true
    }) == .progress)
  #expect(output.count == 2)
  #expect(output[0] != perfettoLossMarker())
  #expect(output[1] == exportedSamplePacket(track: exported.track, sample: sample))
  #expect(exported.consumed == sample.length)
  #expect(exported.step(sink: { _ in true }) == .empty)
}

@Test func lossExportStateIsMonotonicAndBackpressureExact() throws {
  var state = PerfettoLossExportState()
  #expect(state.step(current: 0, sink: { _ in true }) == .empty)

  var calls = 0
  #expect(
    state.step(current: 7, sink: { _ in
      calls += 1
      return false
    }) == .backpressure)
  #expect(calls == 1)
  #expect(state.exportedCount == 0)

  var output: [[UInt8]] = []
  #expect(
    state.step(current: 9, sink: {
      output.append($0)
      return true
    }) == .progress)
  #expect(output == [perfettoLossMarker()])
  #expect(state.exportedCount == 9)
  #expect(state.step(current: 9, sink: { _ in true }) == .empty)
  #expect(state.step(current: 8, sink: { _ in true }) == .invalid)
}
