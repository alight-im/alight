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

/// Best-of-several thread-CPU time per call, so a preempted batch on a shared
/// machine does not decide the result.
private func bestNanosecondsEach(batch: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<8 {
    let start = cpuNanoseconds()
    for _ in 0..<batch { body() }
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(batch)
}

// Section 28.2: tracing costs a site nothing measurable while its class is
// off, and an enabled emission costs the same on a 256-CPU machine with the
// largest rings as on one CPU with the smallest.
@Test func emitSiteCostIsFlatInCPUCountAndRingCapacity() throws {
  func cost(cpus: UInt64, capacity: UInt64) throws -> (disabled: Double, enabled: Double) {
    let box = try #require(TestRings(cpus: cpus, capacity: capacity))
    let views = try (0..<cpus).map {
      try #require(box.view($0))
    }
    var clock: UInt64 = 0
    var next: UInt64 = 0
    var stored: UInt64 = 0
    func site() {
      // Stride over the CPUs so the large case is not one hot ring.
      next = (next &* 5 &+ 1) & (cpus - 1)
      clock += 1
      let result = box.emit(.contextSwitch, cpu: next, at: { clock }) {
        .contextSwitch(previousThread: clock, nextThread: clock + 1)
      }
      if result == .stored {
        stored += 1
        // The service keeps up: release what was just published.
        views[Int(next)].releaseTail(views[Int(next)].head())
      }
    }
    // The untraced site is measured as a kernel path holds it: inlined into
    // its caller, not behind the fixture's forwarding call.
    let disabled = bestNanosecondsEach(batch: 20_000) {
      next = (next &* 5 &+ 1) & (cpus - 1)
      clock += 1
      let result = box.rings.emit(.contextSwitch, cpu: next, at: { clock }) {
        .contextSwitch(previousThread: clock, nextThread: clock + 1)
      }
      if result == .stored { stored += 1 }
    }
    #expect(stored == 0)
    #expect(box.enable(.contextSwitch))
    let enabled = bestNanosecondsEach(batch: 20_000, site)
    #expect(stored == 160_000)
    return (disabled, enabled)
  }
  let small = try cost(cpus: 1, capacity: 64)
  let large = try cost(cpus: 256, capacity: 65_536)
  #if DEBUG
    let disabledBudget = 150.0
  #else
    let disabledBudget = 10.0
  #endif
  #expect(small.disabled <= disabledBudget, "disabled site: \(small.disabled) ns")
  #expect(large.disabled <= disabledBudget, "disabled site, 256 CPUs: \(large.disabled) ns")
  // 256 times the rings and 1,024 times the slots: cache misses, not a scan.
  #expect(
    large.enabled <= small.enabled * 8 + 400,
    "1 CPU: \(small.enabled) ns, 256 CPUs: \(large.enabled) ns")
}
