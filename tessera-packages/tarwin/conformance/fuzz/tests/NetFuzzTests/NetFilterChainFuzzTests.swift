import FuzzCore
import NetFuzz
import Testing

@Test func filterChainSeedsCoverTheIdentityLattice() {
  let engine = FuzzEngine<NetFilterChainFuzz>(seed: 0x6669_6c74_6368)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  #expect(engine.knownEdges.contains {
    $0.hasPrefix("attach:direction:ingress:") && $0.contains("expect:true")
  })
  #expect(engine.knownEdges.contains {
    $0.hasPrefix("attach:direction:egress:") && $0.contains("expect:true")
  })
  #expect(engine.knownEdges.contains { $0.contains("zero:true") })
  #expect(engine.knownEdges.contains { $0.contains("duplicate:true") })
  #expect(engine.knownEdges.contains { $0.contains("full:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("detach:") && $0.contains("live:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("detach:") && $0.contains("live:false") })
}

@Test func mutatedFilterChainOperationsMatchTheOracle() {
  var engine = FuzzEngine<NetFilterChainFuzz>(seed: 0x6e66_6c74_6368)
  engine.run(iterations: 3_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(NetFilterChainFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.knownEdges.contains { $0.contains("mode:0") })
  #expect(engine.knownEdges.contains { $0.contains("mode:3") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("operations:") && $0.contains("partial:true") })
}
