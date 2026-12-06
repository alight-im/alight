import TarwinTrace
import Testing

@testable import PerfettoExport

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func sampleBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func benchmarkSampleBytes() -> (bytes: [UInt8], length: UInt64)? {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  var frameIndex: UInt64 = 0
  let length = writePerformanceSample(
    1, 44, backend: .framePointer, firstFrame: 1,
    frameStep: { _ in
      guard frameIndex < PerformanceSampleLayout.callersPerChain else { return nil }
      frameIndex += 1
      return (next: frameIndex == PerformanceSampleLayout.callersPerChain ? 0 : 1,
        pc: 0x1000 + frameIndex * 0x20)
    },
    shadowPC: { index in
      index < PerformanceSampleLayout.callersPerChain ? 0x8000 + index * 0x20 : nil
    },
    capacity: UInt64(bytes.count),
    write: {
      bytes[Int($0)] = $1
      return true
    })
  return length == 0 ? nil : (bytes, length)
}

/// Scale benchmark for §28.3 sample export. One step validates one bounded
/// canonical record, formats its bounded chains and emits one packet. It must
/// not scan prior samples or become slower merely because the series has a
/// long export history.
@Test func performanceSampleExportCostDoesNotGrowWithHistory() throws {
  var allocator = try #require(PerfettoTrackAllocator(firstTrack: 1, counterCapacity: 0))
  guard var series = PerfettoPerformanceSampleSeries(allocator: &allocator, label: "session")
  else {
    Issue.record("sample series allocation failed")
    return
  }
  var sample = try #require(benchmarkSampleBytes())
  let iterations = 40_000
  let batch = 10_000
  var batchTimes: [UInt64] = []
  var failures = 0
  var start = sampleBenchmarkNanoseconds()
  for iteration in 0..<iterations {
    let time = UInt64(iteration + 1)
    for byte in 0..<8 {
      sample.bytes[8 + byte] = UInt8(truncatingIfNeeded: time >> UInt64(byte * 8))
    }
    let result = series.step(
      length: sample.length, byte: { sample.bytes[Int($0)] }, sink: { _ in true })
    if result != .progress { failures += 1 }
    if (iteration + 1) % batch == 0 {
      let end = sampleBenchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }
  #expect(failures == 0)
  #expect(batchTimes.count == iterations / batch)
  guard let first = batchTimes.prefix(1).min(), let last = batchTimes.suffix(1).min(),
    let finalBatch = batchTimes.last
  else { return }
  print(
    "performance sample export: \(Double(finalBatch) / Double(batch)) ns/sample at max chains; batches \(batchTimes)")
  // History is one scalar comparison. The allowance distinguishes accidental
  // rescanning of exported samples from noise on the shared machine.
  #expect(last <= first * 5 + 20_000_000)
}

private final class BenchmarkExportSampleRing {
  let buffer: UnsafeMutableRawBufferPointer
  private var producer: PerformanceSampleRingProducer

  init?(capacity: UInt64) {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity) else {
      return nil
    }
    buffer = .allocate(byteCount: Int(bytes), alignment: 4096)
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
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

/// Scale benchmark for the composed sample ring export. Each step performs
/// the bounded circular copy, full canonical validation, chain formatting and
/// one tail release. That cost must remain independent of ring capacity and
/// export history.
@Test func performanceSampleRingExportCostDoesNotGrowWithCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let ring = try #require(BenchmarkExportSampleRing(capacity: capacity))
    var allocator = try #require(PerfettoTrackAllocator(firstTrack: 1, counterCapacity: 0))
    guard
      var exported = PerfettoPerformanceSampleRing(
        mapping: ring.buffer, allocator: &allocator, label: "session"),
      var sample = benchmarkSampleBytes()
    else {
      Issue.record("sample ring export benchmark did not initialize")
      return .infinity
    }
    func publishAndExport(time: UInt64) -> Bool {
      for byte in 0..<8 {
        sample.bytes[8 + byte] = UInt8(truncatingIfNeeded: time >> UInt64(byte * 8))
      }
      guard ring.publish(sample) == .stored else { return false }
      return exported.step(sink: { _ in true }) == .progress
    }
    for iteration in 0..<history {
      #expect(publishAndExport(time: UInt64(iteration + 1)))
    }
    let batch = 512
    var best = UInt64.max
    var tick = UInt64(history)
    for _ in 0..<4 {
      let start = sampleBenchmarkNanoseconds()
      for _ in 0..<batch {
        tick += 1
        #expect(publishAndExport(time: tick))
      }
      best = min(best, sampleBenchmarkNanoseconds() - start)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 4096, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print(
    "performance sample ring export: 4,096-byte ring \(small) ns/sample; 65,536-byte ring after 20,000 samples \(large) ns/sample")
  #expect(large <= small * 8 + 20_000)
}
