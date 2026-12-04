import FuzzCore
import NetFuzz
import Testing

@Test func wellFormedPacketsAreAcceptedOnEveryPath() {
  let engine = FuzzEngine<NetFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for outcome in [
    "tcp-accepted", "udp-accepted", "udp-fragment", "udp-invalid", "icmp-error", "icmp-echo",
    "frame-accepted", "done-accepted", "neighbor-reply", "shuffle",
  ] {
    #expect(engine.knownEdges.contains("outcome:" + outcome), "\(outcome)")
  }
  // Both families and the extension chain are reached by valid traffic.
  #expect(engine.knownEdges.contains { $0.hasPrefix("tcp:v6:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("tcp:v6:false") })
  #expect(engine.knownEdges.contains("tcp:extension-chain"))
  #expect(engine.knownEdges.contains { $0.hasPrefix("icmp:v6:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("reassembly:c") })
  // Ordered-fragment differential reassembly runs in both address families.
  #expect(engine.knownEdges.contains { $0.hasPrefix("shuffle:v6:false:") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("shuffle:v6:true:") })
}

@Test func mutatedPacketsAreNeverAcceptedAgainstTheirOwnBytes() {
  var engine = FuzzEngine<NetFuzz>(seed: 0x6e65_7470_6b74)
  engine.run(iterations: 60_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(NetFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > NetFuzz.seeds().count)
  for outcome in ["tcp-refused", "icmp-refused", "frame-refused", "neighbor-silent"] {
    #expect(engine.knownEdges.contains("outcome:" + outcome), "\(outcome)")
  }
}
