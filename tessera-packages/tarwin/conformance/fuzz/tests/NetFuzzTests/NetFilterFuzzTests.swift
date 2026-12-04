import FuzzCore
import NetFuzz
import Testing

@Test func filterContextsServeExactBoundedReads() {
  let engine = FuzzEngine<NetFilterFuzz>(seed: 0x6e65_7466_6c74)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "context:packet:direction:ingress",
    "context:packet:direction:egress",
    "context:endpoint",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  // The seed corpus reaches both sides of the boundary: an exact in-range
  // read and an out-of-range or invalid-width miss.
  #expect(engine.knownEdges.contains { $0.hasPrefix("read:") && $0.contains("hit:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("read:") && $0.contains("hit:false") })
}

@Test func mutatedFilterReadsStayInsideThePacket() {
  var engine = FuzzEngine<NetFilterFuzz>(seed: 0x706b_7466_6c74)
  engine.run(iterations: 8_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(NetFilterFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.knownEdges.contains("packet:empty:true:length:0"))
  #expect(engine.knownEdges.contains { $0.contains("width-valid:false") })
  #expect(engine.knownEdges.contains { $0.contains("width-valid:true") })
}
