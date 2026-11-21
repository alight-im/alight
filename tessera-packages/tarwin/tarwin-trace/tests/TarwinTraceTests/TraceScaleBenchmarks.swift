import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func traceBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for the §28.2 per-CPU canonical production path. Each hit
/// writes one fixed 32-byte slot and publishes one head; neither the rule nor
/// the byte copy may scan prior events or become slower as ring history grows.
@Test func kernelTraceProductionCostDoesNotGrowWithRingHistory() {
  guard var ring = KernelTraceProducer(cpu: 0, capacity: 64) else {
    Issue.record("kernel trace producer initialization")
    return
  }
  var backing = [UInt8](repeating: 0, count: 64 * 32)
  let iterations = 160_000
  let batch = 20_000
  var batchTimes: [UInt64] = []
  var heads = 0
  var unexpected = 0
  var start = traceBenchmarkNanoseconds()
  for iteration in 0..<iterations {
    // Model a service that trails the producer by a fixed number of slots. The
    // cursor arithmetic is part of every hit and remains independent of history.
    let produced = ring.produced
    let consumed = produced > 32 ? produced - 32 : 0
    let result = ring.recordBytes(
      currentCpu: 0,
      TraceRecord(monotonicNanos: UInt64(iteration + 1), kind: .syscall, subject: 1, value: 2),
      consumed: consumed,
      writeByte: { slot, index, byte in backing[Int(slot * 32 + index)] = byte },
      releaseHead: { _ in heads += 1 })
    if result != .stored { unexpected += 1 }
    if (iteration + 1) % batch == 0 {
      let end = traceBenchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(unexpected == 0)
  #expect(heads == iterations)
  #expect(ring.produced == UInt64(iterations))
  #expect(batchTimes.count == iterations / batch)
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perOperation = Double(finalBatch) / Double(batch)
  print("kernel trace production: \(perOperation) ns per event in the final batch")
  print("kernel trace production batch times (ns per \(batch)): \(batchTimes)")
  // Compare least-interrupted batches on this shared machine. Scanning prior
  // slots or records would diverge far beyond this noise allowance.
  #expect(last <= first * 5)
  #expect(perOperation < 20_000)
}
