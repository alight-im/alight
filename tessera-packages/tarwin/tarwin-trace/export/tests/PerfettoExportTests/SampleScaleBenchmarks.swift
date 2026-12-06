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
