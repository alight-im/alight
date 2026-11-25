import FuzzCore
import GpuFuzz
import Testing

@Test func fenceSeedsReachEveryVerdictClassAndState() {
  let engine = FuzzEngine<GpuFenceFuzz>(seed: 1)
  // The seeds alone must reach the rights verdicts, the capacity limit,
  // cancellation, removal and both construction outcomes: a harness whose
  // valid inputs never park would test nothing but the first check.
  for edge in [
    "init-accepted", "init-refused", "verdict:parked", "verdict:ready", "verdict:full",
    "verdict:denied", "verdict:invalid-handle", "verdict:wrong-type", "verdict:invalid-value",
    "verdict:device-removed", "cancel-live", "cancel-dead", "capacity-full",
    "disconnect-with-waiters", "disconnect-again",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
}

@Test func fenceScriptsNeverBreakTheTimeline() {
  var engine = FuzzEngine<GpuFenceFuzz>(seed: 0x6770_7566_656e_6365)
  engine.run(iterations: 150_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record(
      "counterexample \(fuzzHex(input).prefix(4200)) -> \(GpuFenceFuzz.evaluate(input).failures.sorted())"
    )
  }
  #expect(engine.corpusEntryCount > GpuFenceFuzz.seeds().count)
}
