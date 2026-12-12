import FuzzCore
import PackagingFuzz
import Testing

@Test func seedArchivesReachValidAndMalformedVerificationBehavior() {
  let engine = FuzzEngine<PackagingArchiveFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for edge in [
    "outcome:archive-document", "outcome:archive-mutation",
    "archive:oracle:true", "archive:oracle:false",
    "archive:accepted:true", "archive:accepted:false",
    "archive:error:malformed", "archive:error:package-digest", "archive:error:object-digest",
  ] {
    #expect(reached.contains(edge), "seeds do not reach \(edge)")
  }
  for variant in 0..<24 {
    #expect(reached.contains("archive:variant:\(variant)"), "seeds do not reach variant \(variant)")
  }
}

@Test func mutatedTrainPackageArchivesDoNotEscapeVerification() {
  var engine = FuzzEngine<PackagingArchiveFuzz>(seed: 0x706b_6131)
  let executions = engine.executions
  engine.run(iterations: 1_000)
  #expect(engine.executions == executions + 1_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
}
