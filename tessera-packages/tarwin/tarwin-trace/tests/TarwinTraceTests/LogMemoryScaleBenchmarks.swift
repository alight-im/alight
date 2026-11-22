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
