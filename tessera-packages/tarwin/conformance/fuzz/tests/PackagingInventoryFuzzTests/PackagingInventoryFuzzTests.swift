import FuzzCore
import PackagingFuzz
import Testing

@Test func seedInventoryDocumentsReachValidAndMalformedDecodeBehavior() {
  let engine = FuzzEngine<PackagingInventoryFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for edge in [
    "outcome:trl-document", "outcome:trb-document",
    "outcome:trl-mutation", "outcome:trb-mutation",
    "inventory:oracle:true", "inventory:oracle:false",
    "inventory:accepted:true", "inventory:accepted:false",
    "inventory:error:malformed", "inventory:error:digest",
  ] {
    #expect(reached.contains(edge), "seeds do not reach \(edge)")
  }
  for variant in 0..<12 {
    #expect(reached.contains("inventory:variant:\(variant)"), "seeds do not reach variant \(variant)")
  }
}

@Test func mutatedReleaseInventoriesDoNotEscapeTheCanonicalDecoders() {
  var engine = FuzzEngine<PackagingInventoryFuzz>(seed: 0x7472_6c31)
  let executions = engine.executions
  engine.run(iterations: 2_000)
  #expect(engine.executions == executions + 2_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
}
