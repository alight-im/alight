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
  let batchIterations = 10_000

  func batch(
    _ attachment: borrowing ProbeAttachment,
    instructions: inout UInt64, entries: inout UInt64, accepted: inout UInt64
  ) -> UInt64 {
    let start = threadCPUNanoseconds()
    for _ in 0..<batchIterations {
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
    return threadCPUNanoseconds() - start
  }

  // Shared CI machines can interrupt or cache-thrash one contiguous sample even
  // though thread CPU time excludes the preemption itself. Warm the loop once,
  // then use the best of several equal batches as the dispatcher's intrinsic
  // host cost; a real validation or metering regression raises every batch.
  _ = batch(attachment, instructions: &instructions, entries: &entries, accepted: &accepted)
  var best = UInt64.max
  for _ in 0..<7 {
    best = min(
      best, batch(attachment, instructions: &instructions, entries: &entries, accepted: &accepted))
  }
  let iterations = UInt64(batchIterations * 8)
  #expect(accepted == iterations && entries == iterations)
  let nanosecondsEach = Double(best) / Double(batchIterations)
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
