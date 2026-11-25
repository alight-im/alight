import FuzzCore
import NetFuzz
import Testing

@Test func seedStreamsReassembleAsThePeerSent() {
  let engine = FuzzEngine<TcpStreamFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  // The seeds reach the behavioral classes of the surface: bytes delivered,
  // out-of-order retention, a FIN stream ending and a refused reader.
  for edge in ["read:bytes", "stream:fin", "segment:fin"] {
    #expect(engine.knownEdges.contains(edge), "\(edge) in \(engine.knownEdges.sorted())")
  }
}

@Test func aHostilePeerNeverMovesTheStreamOffWhatWasSent() {
  var engine = FuzzEngine<TcpStreamFuzz>(seed: 0x7437_7072_6563)
  engine.run(iterations: 60_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(TcpStreamFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > TcpStreamFuzz.seeds().count)
  // Mutation reaches both ends of the admission rule and the window edge.
  for edge in ["segment:kept", "segment:dropped", "segment:refused", "peek"] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}
