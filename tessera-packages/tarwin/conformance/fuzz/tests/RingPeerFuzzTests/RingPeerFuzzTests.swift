import FuzzCore
import RingPeerFuzz
import Testing

@Test func honestPeersTransferAndCaughtPeersNeverDoAgain() {
  let engine = FuzzEngine<RingPeerFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:reader", "outcome:writer", "outcome:drain", "outcome:attach-refused",
    "outcome:frame-accepted", "outcome:frame-refused", "reader:step:transferred",
    "reader:step:wait", "reader:step:invalid-peer", "writer:step:transferred", "writer:step:wait",
    "writer:step:invalid-peer",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  // A drain stops for each of its reasons and re-offers a refused record.
  for stop in ["idle", "budget", "capacity", "invalidPeer"] {
    #expect(engine.knownEdges.contains { $0.hasPrefix("drain:drain:\(stop)") }, "\(stop)")
  }
}

@Test func hostileWritesNeverMoveTheKernelOutsideItsOwnWords() {
  var engine = FuzzEngine<RingPeerFuzz>(seed: 0x7269_6e67)
  engine.run(iterations: 3_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(RingPeerFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > RingPeerFuzz.seeds().count)
}
