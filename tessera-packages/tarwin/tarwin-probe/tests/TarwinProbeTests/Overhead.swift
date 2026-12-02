import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinProbe

// Thread CPU time, so a preempted or migrated test thread does not bill other
// processes' work to the dispatcher measurement. The 50 ns budget is execution
// cost, not wall time on a shared machine.
private func threadCPUNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

// Host regression measurement for the dispatcher portion of §27.4's ≤50 ns
// trivial-probe budget. This is not the reference-device conformance result:
// it exists so a regression in validation or metering is visible in the same
// package instead of being discovered only by the annual hardware gate.
@Test func trivialProbeDispatcherStaysWithinTheFiftyNanosecondBudget() {
  var attachment = ProbeAttachment()
  attachment.image = 1
  attachment.hookToken = 2
  attachment.hook = .audit
  attachment.verifiedCost = 4

  var instructions: UInt64 = 0
  var entries: UInt64 = 0
  var accepted: UInt64 = 0
  let iterations = 100_000
  let start = threadCPUNanoseconds()
  for _ in 0..<iterations {
    let result = runProbe(
      attachment, .audit, 2,
      {
        instructions += 1
        return instructions
      },
      {
        entries += 1
        return .none
      })
    if case .completed(.none) = result { accepted += 1 }
  }
  let end = threadCPUNanoseconds()
  #expect(accepted == iterations && entries == iterations)
  let nanosecondsEach = Double(end - start) / Double(iterations)
  // SwiftPM's unoptimized debug test build cannot inline the meter and probe
  // closures, so it is a regression harness rather than the hardware gate. The
  // optimized build keeps the normative 50 ns assertion.
  #if DEBUG
    let budget = 150.0
  #else
    let budget = 50.0
  #endif
  #expect(nanosecondsEach <= budget)
}
