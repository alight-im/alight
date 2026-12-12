import FuzzCore
import PackagingFuzz
import Testing

@Test func seedDocumentsReachValidAndMalformedMetadataAndCatalogBehavior() {
  let engine = FuzzEngine<PackagingFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for edge in [
    "outcome:metadata-document", "outcome:catalog-document",
    "outcome:metadata-mutation", "outcome:catalog-mutation", "outcome:catalog-construction",
    "metadata:oracle:true", "metadata:oracle:false",
    "metadata:accepted:true", "metadata:accepted:false",
    "catalog:oracle:true", "catalog:oracle:false",
    "catalog:accepted:true", "catalog:accepted:false",
    "catalog-construction:accepted:true", "catalog-construction:accepted:false",
  ] {
    #expect(reached.contains(edge), "seeds do not reach \(edge)")
  }
  for variant in 0..<16 {
    #expect(reached.contains("metadata:variant:\(variant)"), "seeds do not reach metadata variant \(variant)")
    #expect(reached.contains("catalog:variant:\(variant)"), "seeds do not reach catalog variant \(variant)")
  }
  for variant in 0..<9 {
    #expect(
      reached.contains("catalog-construction:variant:\(variant)"),
      "seeds do not reach catalog construction variant \(variant)")
  }
}

@Test func mutatedReleaseDiscoveryDocumentsDoNotEscapeTheCanonicalDecoders() {
  var engine = FuzzEngine<PackagingFuzz>(seed: 0x706b_6770)
  let executions = engine.executions
  engine.run(iterations: 2_000)
  #expect(engine.executions == executions + 2_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
}
