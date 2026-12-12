import FuzzCore
import PackagingFuzz
import Testing

@Test func seedEvidenceSetsReachValidMalformedAndConstructionBehavior() {
  let engine = FuzzEngine<PackagingEvidenceSetFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for edge in [
    "outcome:evidence-set-document", "outcome:evidence-set-mutation",
    "outcome:evidence-set-construction",
    "evidence-set:oracle:true", "evidence-set:oracle:false",
    "evidence-set:accepted:true", "evidence-set:accepted:false",
    "evidence-set:error:malformed", "evidence-set:error:digest",
    "evidence-set:error:invalid", "evidence-set:error:duplicate",
  ] {
    #expect(reached.contains(edge), "seeds do not reach \(edge)")
  }
  for variant in 0..<24 {
    #expect(
      reached.contains("evidence-set:variant:\(variant)"),
      "seeds do not reach variant \(variant)")
  }
  for variant in 0..<8 {
    #expect(
      reached.contains("evidence-set:construction-variant:\(variant)"),
      "seeds do not reach construction variant \(variant)")
  }
}

@Test func mutatedValidationEvidenceSetsDoNotEscapeTheCanonicalDecoder() {
  var engine = FuzzEngine<PackagingEvidenceSetFuzz>(seed: 0x7476_6531)
  let executions = engine.executions
  engine.run(iterations: 2_000)
  #expect(engine.executions == executions + 2_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
}
