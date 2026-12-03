import FuzzCore
import ProbeFuzz
import Testing

@Test func soundGraphsVerifyAndEveryConstructOutsideTheProfileIsRefused() {
  let engine = FuzzEngine<ProbeVerifierFuzz>(seed: 1)
  #expect(engine.failures.isEmpty)
  for edge in [
    "outcome:verify:verified", "outcome:verify:refused", "verify:refused:forbidden",
    "verify:refused:bounds", "verify:refused:budget", "verify:refused:invalidGraph",
    "verify:refused:hookEffect", "verify:refused:mapAccess", "verify:refused:empty",
    "verify:refused-for:verified-forbidden-construct", "verify:refused-for:verified-unbounded",
    "verify:refused-for:verified-over-instruction-limit",
    "verify:refused-for:verified-recursive-graph",
    "verify:refused-for:verified-context-outside-lanes",
    "verify:refused-for:verified-map-access-outside-map",
    "verify:refused-for:verified-effect-outside-hook", "verify:cost:limit",
    "verify:artifact:carried", "outcome:artifact:accepted", "outcome:artifact:refused",
    "artifact:refused:short", "artifact:refused:length", "artifact:refused:content",
    "outcome:emit:image", "emit:none:flags", "emit:none:manifest", "emit:none:entry",
    "emit:none:write", "emit:kernel:takes:true",
  ] {
    #expect(engine.knownEdges.contains(edge), "seeds do not reach \(edge)")
  }
}

@Test func noMutatedGraphArtifactOrEmissionEscapesTheVerifier() {
  var engine = FuzzEngine<ProbeVerifierFuzz>(seed: 0x7665_7269)
  let seeded = engine.corpusEntryCount
  _ = engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty)
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
  #expect(engine.corpusEntryCount > seeded)
}
