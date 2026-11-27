import FuzzCore
import NetFuzz
import Testing

@Test func endpointCreateSeedsCoverSuccessAndEveryRefusalOrder() {
  let engine = FuzzEngine<EndpointCreateFuzz>(seed: 0x656e_6470_6372)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  #expect(engine.knownEdges.contains {
    $0.contains("arguments-valid:true") && $0.contains("entitled:true")
      && $0.contains("mint-fails:false")
  })
  #expect(engine.knownEdges.contains { $0.contains("arguments-valid:false") })
  #expect(engine.knownEdges.contains {
    $0.contains("arguments-valid:true") && $0.contains("entitled:false")
  })
  #expect(engine.knownEdges.contains { $0.contains("mint-fails:true") })
  #expect(engine.knownEdges.contains { $0.contains("background:true") })
  for mode in 0...3 {
    #expect(engine.knownEdges.contains { $0.contains("family-mode:\(mode)") }, "family mode \(mode)")
    #expect(engine.knownEdges.contains { $0.contains("entitlement-mode:\(mode)") }, "entitlement mode \(mode)")
  }
}

@Test func mutatedEndpointCreateCallsMatchTheIndependentOracle() {
  var engine = FuzzEngine<EndpointCreateFuzz>(seed: 0x6372_6561_7465)
  engine.run(iterations: 5_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(EndpointCreateFuzz.evaluate(input).failures.sorted())")
  }
}
