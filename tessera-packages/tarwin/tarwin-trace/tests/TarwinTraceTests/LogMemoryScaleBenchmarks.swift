import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private func bestNanosecondsEach(batch: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<8 {
    let start = cpuNanoseconds()
    for _ in 0..<batch { body() }
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(batch)
}

// Section 28.1: a disabled entry costs its site one compare, and a recorded
// entry costs the same in the largest ring after a long history as in the
// smallest ring at boot.
@Test func kernelLogSiteCostIsFlatInRingCapacityAndHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> (disabled: Double, enabled: Double) {
    var filter = KernelLogFilter(defaultLevel: .trace)
    filter.set(.net, minimum: nil)
    let box = try #require(TestLog(capacity: capacity, filter: filter))
    var clock: UInt64 = 0
    var stored = 0
    func site(_ category: KernelCategory) {
      clock += 1
      let result = box.log.log(category, .info, cpu: clock & 7, at: { clock }, "queue drained")
      if result == .stored {
        stored += 1
        box.view.releaseTail(box.view.head())
      }
    }
    for _ in 0..<history { site(.block) }
    #expect(stored == history)
    // The disabled site is measured as a kernel path holds it: inlined into
    // its caller, not behind the fixture's forwarding call.
    let disabled = bestNanosecondsEach(batch: 20_000) {
      clock += 1
      if box.log.log(.net, .info, cpu: clock & 7, at: { clock }, "queue drained") == .stored {
        stored += 1
      }
    }
    #expect(stored == history)
    let enabled = bestNanosecondsEach(batch: 5_000) { site(.block) }
    #expect(stored == history + 40_000)
    return (disabled, enabled)
  }
  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 300_000)
  // A disabled entry does none of an entry's work, whatever the ring holds.
  #expect(
    small.disabled * 4 <= small.enabled,
    "disabled: \(small.disabled) ns, recorded: \(small.enabled) ns")
  #expect(
    large.disabled <= small.disabled * 4 + 50,
    "disabled, 64 records: \(small.disabled) ns, 65,536: \(large.disabled) ns")
  #expect(
    large.enabled <= small.enabled * 4 + 400,
    "64 records: \(small.enabled) ns, 65,536 after 300,000: \(large.enabled) ns")
}

// Section 28.4: reading a byte of the panic record's log or trace tail costs
// the same in the largest rings of a many-CPU machine after a long history as
// in the smallest rings of one CPU.
@Test func panicTailByteCostIsFlatInRingCapacityCPUsAndHistory() throws {
  func cost(cpus: UInt64, capacity: UInt64, history: UInt64) throws -> Double {
    let log = try #require(TestLog(capacity: capacity))
    let rings = try #require(TestRings(cpus: cpus, capacity: capacity))
    #expect(rings.enable(.wake))
    var index: UInt64 = 0
    while index < history {
      let cpu = index % cpus
      _ = log.log.log(.sched, .info, cpu: cpu, at: { index }, "woke")
      _ = rings.emit(.wake, cpu: cpu, at: { index }) { .wakeUp(thread: index, wakerThread: 0) }
      // The services keep up, so the rings wrap.
      log.view.releaseTail(log.view.head())
      if let view = rings.view(cpu) { view.releaseTail(view.head()) }
      index += 1
    }
    let tail = rings.rings.tail()
    let logBytes = log.log.tailBytes
    let traceBytes = tail.byteCount
    #expect(logBytes != 0 && traceBytes != 0)
    var offset: UInt64 = 0
    var sum: UInt64 = 0
    let each = bestNanosecondsEach(batch: 20_000) {
      offset = offset &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      sum &+= UInt64(log.log.tailByte((offset >> 16) % logBytes))
      sum &+= UInt64(tail.byte((offset >> 16) % traceBytes))
    }
    #expect(sum != 0)
    return each
  }
  let small = try cost(cpus: 1, capacity: 64, history: 64)
  let large = try cost(cpus: 16, capacity: 16_384, history: 400_000)
  #expect(
    large <= small * 4 + 200,
    "1 CPU, 64 records: \(small) ns, 16 CPUs, 16,384 records after 400,000 events: \(large) ns")
}

// Section 28.4 rule 2: mirroring a panic record to the firmware store costs
// the same per byte for the largest record as for a small one, whatever the
// store already holds.
@Test func firmwareMirrorCostPerByteIsFlatInRecordSizeAndStoredRecords() throws {
  func cost(bytes: Int, stored: Int) throws -> Double {
    let firmware = ErstFirmware()
    firmware.recordLimit = stored + 1
    for identifier in 0..<stored { firmware.addForeignRecord(identifier: UInt64(identifier + 10)) }
    let store = try #require(ErstStore(firmware))
    let record = [UInt8](repeating: 0x5a, count: bytes)
    var done = true
    let each = bestNanosecondsEach(batch: max(1, 400_000 / bytes)) {
      done =
        done
        && store.writePanic(identifier: 5, length: UInt64(bytes), byte: { record[Int($0)] })
          == .done
    }
    #expect(done)
    return each / Double(bytes)
  }
  let small = try cost(bytes: 4_096, stored: 0)
  let large = try cost(bytes: 1_048_576, stored: 20_000)
  #expect(
    large <= small * 4 + 50,
    "4 KiB into an empty store: \(small) ns/byte, 1 MiB into 20,000 records: \(large) ns/byte")
}

// A ring nobody reads gives up its oldest record for each new one. That
// costs a site the same whether the ring is the smallest or the largest and
// whether it has wrapped once or thousands of times, and stays close to what
// a site pays when a service keeps the ring empty.
@Test func unattendedSiteCostIsFlatInRingCapacityAndHistory() throws {
  func cost(capacity: UInt64, history: UInt64, unattended: Bool) throws -> (log: Double, trace: Double) {
    let log = try #require(TestLog(capacity: capacity))
    let rings = try #require(TestRings(cpus: 1, capacity: capacity))
    let view = try #require(rings.view(0))
    #expect(rings.enable(.wake))
    #expect(log.unattended(unattended) && rings.unattended(unattended))
    var clock: UInt64 = 0
    var stored: UInt64 = 0
    func logSite() {
      clock += 1
      if log.log.log(.sched, .info, cpu: 0, at: { clock }, "woke") == .stored { stored += 1 }
      if !unattended { log.view.releaseTail(log.view.head()) }
    }
    func traceSite() {
      clock += 1
      let result = rings.emit(.wake, cpu: 0, at: { clock }) { .wakeUp(thread: clock, wakerThread: 0) }
      if result == .stored { stored += 1 }
      if !unattended { view.releaseTail(view.head()) }
    }
    for _ in 0..<history {
      logSite()
      traceSite()
    }
    let logEach = bestNanosecondsEach(batch: 20_000, logSite)
    let traceEach = bestNanosecondsEach(batch: 20_000, traceSite)
    // Every write was kept: none found the ring full.
    #expect(stored == history * 2 + 320_000)
    return (logEach, traceEach)
  }
  let attended = try cost(capacity: 64, history: 1_000, unattended: false)
  let small = try cost(capacity: 64, history: 1_000, unattended: true)
  let large = try cost(capacity: 65_536, history: 400_000, unattended: true)
  #expect(small.log <= attended.log * 3 + 200, "log: \(attended.log) ns attended, \(small.log) ns unattended")
  #expect(small.trace <= attended.trace * 3 + 200, "trace: \(attended.trace) ns attended, \(small.trace) ns unattended")
  #expect(large.log <= small.log * 8 + 400, "log: \(small.log) ns small, \(large.log) ns large")
  #expect(large.trace <= small.trace * 8 + 400, "trace: \(small.trace) ns small, \(large.trace) ns large")
}
