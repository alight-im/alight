import FuzzCore
import GpuFuzz
import Testing

@Test func doorbellSeedsReachEveryDecisionAndGrantClass() {
  let engine = FuzzEngine<GpuDoorbellFuzz>(seed: 1)
  // The seeds alone must reach grants and refusals of the decision function,
  // sound and unsound page-set shapes, hook refusals and both membership
  // answers: a harness that never grants would test nothing but refusals.
  for edge in [
    "pageset:sound", "pageset:unsound", "decision:granted", "decision:refused",
    "grant:designated", "grant:not-designated", "grant:enforcement-ok",
    "grant:enforcement-refused", "grant:hook-refused", "membership:hit", "membership:miss",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
}

@Test func doorbellScriptsNeverGrantAgainstTheRules() {
  var engine = FuzzEngine<GpuDoorbellFuzz>(seed: 0x646f_6f72_6265_6c6c)
  engine.run(iterations: 150_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record(
      "counterexample \(fuzzHex(input).prefix(4200)) -> \(GpuDoorbellFuzz.evaluate(input).failures.sorted())"
    )
  }
  #expect(engine.corpusEntryCount > GpuDoorbellFuzz.seeds().count)
}
