import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func benchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for the §28.1 disabled-entry fast path. Ordered-list input
/// may be long, but installation compiles it to the fixed category/level matrix:
/// repeated filtered log attempts must not scan list history, allocate, evaluate
/// a message or become slower as prior attempts accumulate.
@Test func disabledKernelLogAdmissionCostDoesNotGrowWithAttemptHistory() {
  let entries = [KernelLogListEntry(category: .gpu, level: .fault, action: .disable)]
    + (0..<511).map { _ in
      KernelLogListEntry(category: .boot, level: .trace, action: .disable)
    }
  guard
    let filter = KernelLogFilter(
      subsystemByteCount: KernelLogSubsystem.byteCount,
      subsystemByte: { KernelLogSubsystem.byte($0) },
      entryCount: UInt64(entries.count),
      entry: { entries[Int($0)] })
  else {
    Issue.record("log-list compilation")
    return
  }

  guard var producer = KernelLogProducer(capacity: 64) else {
    Issue.record("kernel log producer")
    return
  }
  let iterations = 160_000
  let batch = 20_000
  var batchTimes: [UInt64] = []
  var timestamps = 0
  var messageReads = 0
  var writes = 0
  var unexpected = 0
  var start = benchmarkNanoseconds()
  for iteration in 0..<iterations {
    let result = producer.record(
      .gpu, .fault, filter: filter,
      monotonic: {
        timestamps += 1
        return 0
      },
      length: 1,
      readByte: { _ in
        messageReads += 1
        return 0
      },
      tail: { 0 },
      write: { _, _ in writes += 1 },
      publish: { _ in })
    if result != .filtered { unexpected += 1 }
    if (iteration + 1) % batch == 0 {
      let end = benchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(unexpected == 0)
  #expect(timestamps == 0 && messageReads == 0 && writes == 0)
  #expect(batchTimes.count == iterations / batch)
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perOperation = Double(finalBatch) / Double(batch)
  print("disabled kernel-log admission: \(perOperation) ns per attempt in the final batch")
  print("disabled kernel-log admission batch times (ns per \(batch)): \(batchTimes)")
  // Compare least-interrupted batches on this shared machine. A scan of ordered
  // rules or accumulated history would diverge far beyond this noise allowance.
  #expect(last <= first * 5)
  #expect(perOperation < 20_000)
}
