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

/// Scale benchmark for the §28.1 logger-service drain path. Each step parses
/// one fixed 288-byte canonical slot and releases one tail; validation must
/// never scan prior entries or become slower as drained history grows.
@Test func kernelLogDrainCostDoesNotGrowWithRingHistory() {
  let filter = KernelLogFilter(defaultLevel: .trace)
  guard var producer = KernelLogProducer(capacity: 64) else {
    Issue.record("kernel log producer")
    return
  }
  guard var drain = KernelLogDrain(capacity: 64) else {
    Issue.record("kernel log drain")
    return
  }
  var slots = [UInt8](repeating: 0, count: 64 * Int(KernelLogWireLayout.recordBytes))
  var head: UInt64 = 0
  var releasedTail: UInt64 = 0
  let iterations = 160_000
  let batch = 20_000
  var batchTimes: [UInt64] = []
  var delivered: UInt64 = 0
  var unexpected = 0
  var start = benchmarkNanoseconds()
  for iteration in 0..<iterations {
    let written = producer.recordBytes(
      .sched, .info, filter: filter, monotonic: { UInt64(iteration + 1) }, length: 4,
      readByte: { UInt8(65 + Int($0)) },
      tail: { releasedTail },
      writeByte: { slot, index, byte in
        slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)] = byte
      },
      publish: { head = $0 })
    if written != .stored { unexpected += 1 }
    let drained = drain.step(
      head: head,
      copyByte: { slot, index in
        slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)]
      },
      sink: { _ in
        delivered += 1
        return true
      },
      releaseTail: { releasedTail = $0 })
    if drained != .progress { unexpected += 1 }
    if (iteration + 1) % batch == 0 {
      let end = benchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(unexpected == 0)
  #expect(delivered == UInt64(iterations))
  #expect(drain.consumed == UInt64(iterations))
  #expect(batchTimes.count == iterations / batch)
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perOperation = Double(finalBatch) / Double(batch)
  print("kernel log produce+drain: \(perOperation) ns per entry in the final batch")
  print("kernel log produce+drain batch times (ns per \(batch)): \(batchTimes)")
  // Compare least-interrupted batches on this shared machine. Scanning drained
  // history or prior slot bytes would diverge far beyond this noise allowance.
  // The absolute ceiling is generous: the produce+drain pair copies two fixed
  // records byte-by-byte in an unoptimized test build on a shared machine.
  #expect(last <= first * 5)
  #expect(perOperation < 100_000)
}

/// Scale benchmark for §35 diagnostic reporting. A report is one fixed log
/// slot; reporting must not get slower as reports accumulate, and a report
/// the log list disables must cost only the admission test.
@Test func diagnosticReportCostDoesNotGrowWithReportHistory() {
  let filter = KernelLogFilter(defaultLevel: .trace)
  var silenced = KernelLogFilter(defaultLevel: .trace)
  silenced.set(.device, minimum: nil)
  guard var producer = KernelLogProducer(capacity: 64) else {
    Issue.record("kernel log producer")
    return
  }
  var slots = [UInt8](repeating: 0, count: 64 * Int(KernelLogWireLayout.recordBytes))
  var stored = 0
  var head: UInt64 = 0
  func batch(_ count: Int, _ filter: borrowing KernelLogFilter) -> UInt64 {
    let start = benchmarkNanoseconds()
    for iteration in 0..<count {
      let report = TarwinDiagnosticReport.driverRestart(
        device: UInt64(iteration), cause: .watchdogHung)
      let consumed = head > 32 ? head - 32 : 0
      let result = producer.report(
        report, filter: filter, monotonic: { head }, tail: { consumed },
        writeByte: { slot, index, byte in
          slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)] = byte
        }, publish: { head = $0 })
      if result == .stored { stored += 1 }
    }
    return benchmarkNanoseconds() - start
  }
  let count = 5_000
  let disabled = (0..<3).map { _ in batch(count, silenced) }.min()!
  #expect(stored == 0 && head == 0)
  var times: [UInt64] = []
  for _ in 0..<16 { times.append(batch(count, filter)) }
  #expect(stored == count * 16 && head == UInt64(stored))
  let early = times.prefix(3).min()!
  let late = times.suffix(3).min()!
  print(
    "diagnostic report: \(Double(late) / Double(count)) ns stored, "
      + "\(Double(disabled) / Double(count)) ns disabled")
  #expect(late <= early * 5)
  #expect(disabled * 4 <= late)
}

/// Scale benchmark for §28.1 log-list wire installation. Compilation reads a
/// bounded input once and no more: cost must stay proportional to entries, not
/// quadratic in list length. The control-plane output is then the fixed matrix
/// benchmarked above.
@Test func kernelLogListWireCompilationCostIsLinearInEntries() {
  let entry = KernelLogListEntry(category: .sched, level: .info, action: .enable)
  func wire(_ count: UInt64) -> [UInt8] {
    guard let bytes = KernelLogListWireLayout.byteCount(entries: count) else { return [] }
    var output = [UInt8](repeating: 0, count: Int(bytes))
    #expect(
      encodeKernelLogListWire(entryCount: count, entry: { _ in entry }, write: { index, byte in
        output[Int(index)] = byte
        return true
      }))
    return output
  }
  func cost(_ input: [UInt8], rounds: Int) -> UInt64 {
    let start = benchmarkNanoseconds()
    for _ in 0..<rounds {
      if parseKernelLogListWire(length: UInt64(input.count), byte: { input[Int($0)] }) == nil {
        Issue.record("canonical log-list wire rejected")
      }
    }
    return benchmarkNanoseconds() - start
  }
  let small = wire(128)
  let large = wire(4_096)
  #expect(!small.isEmpty && !large.isEmpty)
  let smallCost = cost(small, rounds: 512) / 512
  let largeCost = cost(large, rounds: 64) / 64
  let smallPerEntry = Double(smallCost) / 128
  let largePerEntry = Double(largeCost) / 4_096
  print(
    "kernel log-list wire compile: \(smallPerEntry) ns/entry at 128, \(largePerEntry) ns/entry at 4096"
  )
  #expect(largePerEntry <= smallPerEntry * 8)
  #expect(largePerEntry < 1_000)
}

/// Scale benchmark for the kernel's bounded control application point. A
/// reinstall compiles the same bounded wire input and publishes the same fixed
/// matrix; the writer exclusion work may not accumulate state or become slower
/// as installation history grows.
@Test func kernelLogListWireInstallCostDoesNotGrowWithInstallHistory() {
  let entry = KernelLogListEntry(category: .sched, level: .info, action: .enable)
  guard let bytes = KernelLogListWireLayout.byteCount(entries: 128) else {
    Issue.record("log-list wire size")
    return
  }
  var wire = [UInt8](repeating: 0, count: Int(bytes))
  guard
    encodeKernelLogListWire(entryCount: 128, entry: { _ in entry }, write: { index, byte in
      wire[Int(index)] = byte
      return true
    })
  else {
    Issue.record("log-list wire encoding")
    return
  }
  guard let box = TestLog(capacity: 64, filter: KernelLogFilter(defaultLevel: nil)) else {
    Issue.record("kernel log")
    return
  }
  let iterations = 512
  let batch = 128
  var batchTimes: [UInt64] = []
  var installed: UInt64 = 0
  var start = benchmarkNanoseconds()
  for iteration in 0..<iterations {
    if box.installWire(length: UInt64(wire.count), byte: { wire[Int($0)] }, cpu: UInt64(iteration & 3))
      == .installed
    {
      installed += 1
    }
    if (iteration + 1) % batch == 0 {
      let end = benchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }
  #expect(installed == UInt64(iterations))
  #expect(box.write(.sched, .info, cpu: 0, at: { 1 }, "enabled") == .stored)
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perInstall = Double(finalBatch) / Double(batch)
  print("kernel log-list wire install: \(perInstall) ns per install in the final batch")
  print("kernel log-list wire install batch times (ns per \(batch)): \(batchTimes)")
  #expect(last <= first * 5)
}

// Logger wake publication is a fixed atomic protocol over the shared word:
// it neither scans the ring nor becomes slower after long transport history.
@Test func kernelLogWaitingPublicationCostDoesNotGrowWithCapacityOrHistory() throws {
  func cost(capacity: UInt64) throws -> (cold: UInt64, warm: UInt64) {
    let box = try #require(TestLog(capacity: capacity))
    var clock: UInt64 = 0
    var wakes: UInt64 = 0
    func publication() {
      clock += 1
      box.view.announceWaiting()
      let written = box.writeDetailed(.boot, .info, cpu: 0, at: { clock }, "wake")
      if written.wakeReader { wakes += 1 }
      box.view.releaseTail(box.view.head())
    }
    func batch() -> UInt64 {
      let start = benchmarkNanoseconds()
      for _ in 0..<1_000 { publication() }
      return benchmarkNanoseconds() - start
    }
    let cold = batch()
    #expect(wakes == 1_000)
    for _ in 0..<100 { _ = batch() }
    let warm = batch()
    return (cold, warm)
  }
  let small = try cost(capacity: 64)
  let large = try cost(capacity: 65_536)
  print(
    "kernel log waiting publication: small \(small.cold)/\(small.warm) ns per 1,000; large \(large.cold)/\(large.warm)")
  #expect(small.warm <= small.cold * 6 + 200_000)
  #expect(large.warm <= large.cold * 6 + 200_000)
  #expect(large.warm <= small.warm * 8 + 500_000)
}
