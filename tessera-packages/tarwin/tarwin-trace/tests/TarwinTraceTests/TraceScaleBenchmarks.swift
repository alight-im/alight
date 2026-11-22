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

/// Scale benchmark for the §28.2 per-thread user trace production path. An
/// enabled write copies one fixed 256-byte record and publishes one head; a
/// disabled write is the mandated single enabled-bit compare with no timestamp,
/// content evaluation or ring work. Neither may scan ring history.
@Test func userTraceProductionCostDoesNotGrowWithRingHistory() {
  guard var producer = UserTraceProducer(thread: 7, capacity: 64) else {
    Issue.record("user trace producer")
    return
  }
  var backing = [UInt8](repeating: 0, count: 64 * Int(UserTraceLayout.recordBytes))
  let iterations = 160_000
  let batch = 20_000
  var batchTimes: [UInt64] = []
  var heads = 0
  var unexpected = 0
  var start = traceBenchmarkNanoseconds()
  for iteration in 0..<iterations {
    let produced = producer.produced
    let consumed = produced > 32 ? produced - 32 : 0
    let result = producer.write(
      enabled: true, currentThread: 7,
      { UInt64(iteration + 1) },
      .counter, UInt64(iteration), 0,
      3, { UInt8(99 + Int($0)) },
      4, { UInt8(110 + Int($0)) },
      0, { _ in 0 },
      tail: { consumed },
      writeByte: { slot, index, byte in
        backing[Int(slot) * Int(UserTraceLayout.recordBytes) + Int(index)] = byte
      },
      publish: { _ in heads += 1 })
    if result != .stored { unexpected += 1 }
    if (iteration + 1) % batch == 0 {
      let end = traceBenchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(unexpected == 0)
  #expect(heads == iterations)
  #expect(producer.produced == UInt64(iterations))
  #expect(batchTimes.count == iterations / batch)
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perOperation = Double(finalBatch) / Double(batch)
  print("user trace production: \(perOperation) ns per event in the final batch")
  print("user trace production batch times (ns per \(batch)): \(batchTimes)")
  // Compare least-interrupted batches on this shared machine. Scanning prior
  // slots or records would diverge far beyond this noise allowance. The
  // absolute ceiling is generous: each enabled write copies a fixed 256-byte
  // record byte-by-byte in an unoptimized test build.
  #expect(last <= first * 5)
  #expect(perOperation < 100_000)
}

/// The §28.2 disabled fast path, mirroring the kernel-log disabled benchmark:
/// a category the tracer has not enabled costs one enabled-bit compare, so
/// repeated disabled writes must perform no timestamp, content or ring work
/// and must not become slower as attempt history grows.
@Test func disabledUserTraceWriteCostDoesNotGrowWithAttemptHistory() {
  guard var producer = UserTraceProducer(thread: 7, capacity: 64) else {
    Issue.record("user trace producer")
    return
  }
  let iterations = 160_000
  let batch = 20_000
  var batchTimes: [UInt64] = []
  var timestamps = 0
  var contentReads = 0
  var writes = 0
  var unexpected = 0
  var start = traceBenchmarkNanoseconds()
  for iteration in 0..<iterations {
    let result = producer.write(
      enabled: false, currentThread: 7,
      {
        timestamps += 1
        return 0
      },
      .counter, 1, 0,
      3, { _ in contentReads += 1; return 0 },
      4, { _ in contentReads += 1; return 0 },
      0, { _ in contentReads += 1; return 0 },
      tail: { 0 },
      writeByte: { _, _, _ in writes += 1 },
      publish: { _ in writes += 1 })
    if result != .disabled { unexpected += 1 }
    if (iteration + 1) % batch == 0 {
      let end = traceBenchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(unexpected == 0)
  #expect(timestamps == 0 && contentReads == 0 && writes == 0)
  #expect(producer.produced == 0)
  #expect(batchTimes.count == iterations / batch)
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perOperation = Double(finalBatch) / Double(batch)
  print("disabled user trace write: \(perOperation) ns per attempt in the final batch")
  print("disabled user trace write batch times (ns per \(batch)): \(batchTimes)")
  #expect(last <= first * 5)
  #expect(perOperation < 20_000)
}

private func threadCPUNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for the §28.2 kernel emit site. A class nobody traces must
/// cost its site only the gate test, and a traced class one fixed record;
/// neither may depend on how many events the ring has carried.
@Test func kernelEmitSiteCostIsFlatAndAnUntracedClassIsNearlyFree() {
  guard var ring = KernelTraceProducer(cpu: 0, capacity: 64) else {
    Issue.record("kernel trace producer initialization")
    return
  }
  let gate = KernelTraceGate()
  var backing = [UInt8](repeating: 0, count: 64 * 32)
  var now: UInt64 = 0
  var stored = 0
  var evaluated = 0
  func batch(_ count: Int) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<4 {
      let start = threadCPUNanoseconds()
      for _ in 0..<count {
        let produced = ring.produced
        let result = ring.emit(
          .contextSwitch, gate: gate, currentCpu: 0,
          event: {
            evaluated += 1
            return .contextSwitch(previousThread: 7, nextThread: 8)
          },
          monotonic: {
            now += 1
            return now
          },
          consumed: { produced > 32 ? produced - 32 : 0 },
          writeByte: { slot, index, byte in backing[Int(slot * 32 + index)] = byte },
          releaseHead: { _ in })
        if result == .stored { stored += 1 }
      }
      best = min(best, threadCPUNanoseconds() - start)
    }
    return best
  }
  let count = 20_000
  let untraced = batch(count)
  #expect(stored == 0 && evaluated == 0)
  let enabled = gate.set(.contextSwitch, enabled: true)
  #expect(enabled)
  let early = batch(count)
  for _ in 0..<6 { _ = batch(count) }
  let late = batch(count)
  let produced = ring.produced
  #expect(stored == count * 4 * 8 && produced == UInt64(stored))
  print(
    "kernel emit site: untraced \(Double(untraced) / Double(count)) ns, "
      + "traced \(Double(late) / Double(count)) ns per event")
  // After 640,000 events the site costs what it did after 80,000.
  #expect(late <= early * 5)
  // The untraced site does none of the traced site's work.
  #expect(untraced * 4 <= late)
}
