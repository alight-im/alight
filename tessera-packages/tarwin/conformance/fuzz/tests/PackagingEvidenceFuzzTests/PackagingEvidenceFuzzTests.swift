import FuzzCore
import PackagingFuzz
import Testing

@Test func seedEvidenceRecordsReachValidAndMalformedDecodeBehavior() {
  let engine = FuzzEngine<PackagingEvidenceFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for edge in [
    "outcome:evidence-document", "outcome:evidence-mutation",
    "evidence:oracle:true", "evidence:oracle:false",
    "evidence:accepted:true", "evidence:accepted:false",
    "evidence:error:malformed", "evidence:error:digest",
  ] {
    #expect(reached.contains(edge), "seeds do not reach \(edge)")
  }
  for variant in 0..<20 {
    #expect(reached.contains("evidence:variant:\(variant)"), "seeds do not reach variant \(variant)")
  }
}

@Test func mutatedValidationEvidenceDoesNotEscapeTheCanonicalDecoder() {
  var engine = FuzzEngine<PackagingEvidenceFuzz>(seed: 0x7476_7631)
  let executions = engine.executions
  engine.run(iterations: 2_000)
  #expect(engine.executions == executions + 2_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
}
