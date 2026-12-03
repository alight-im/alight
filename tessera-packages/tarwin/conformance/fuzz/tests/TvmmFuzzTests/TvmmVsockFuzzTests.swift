import FuzzCore
import Testing
import TvmmFuzz

@Test func seedGuestsAndHostsAreJudgedOnBothSidesOfTheSocketSwitch() {
  let engine = FuzzEngine<TvmmVsockFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  // Connections made from either side, answered, refused, reset and
  // closed; bytes carried both ways under credit; packets of no
  // connection answered and held back; resets of the device and of the
  // transport.
  for edge in [
    "connect:connected", "connect:pending", "connect:nobody", "guest:request", "packet:2",
    "guest:5:sound", "send:all", "send:part", "send:none", "send:failed", "read:data",
    "read:end", "read:failed", "read:broken", "packet:5", "packet:4", "packet:6", "finish",
    "open:true", "open:false", "open:again", "packet:1", "guest:2:sound", "established",
    "guest:stray", "guest:stray-reset", "packet:3", "transmit:wait", "guest:filtered",
    "guest:1:refused", "guest:2:refused", "guest:5:refused", "guest:6:refused",
    "guest:5:early", "guest:guess", "guest:3:true", "reset", "transport-reset", "event",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func seedMessagesCrossTheSocketSwitchWholeOrNotAtAll() {
  let engine = FuzzEngine<TvmmVsockFuzz>(seed: 2)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  // A message taken whole, refused for want of room and failing; a host
  // message read and one too long for the guest.
  for edge in ["message:taken", "message:refused", "message:failed", "read:message", "read:long"] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

/// Defects of the switch the harness has found and its owner has not fixed
/// (README, open findings).
private let knownSocketSwitchFindings: Set<String> = ["unnegotiated-kind-sent"]

@Test func hostileGuestsAndHostsNeverMoveTheSocketSwitchOffWhatWasSent() {
  var engine = FuzzEngine<TvmmVsockFuzz>(seed: 0x7673_6f63)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 8_000)
  let unknown = engine.failures.subtracting(knownSocketSwitchFindings)
  #expect(unknown.isEmpty, "\(unknown.sorted())")
  for input in engine.counterexampleInputs {
    let failures = TvmmVsockFuzz.evaluate(input).failures.subtracting(knownSocketSwitchFindings)
    if !failures.isEmpty {
      Issue.record("counterexample \(fuzzHex(input)) -> \(failures.sorted())")
      break
    }
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("a stream of messages offered to a guest that did not negotiate them") {
    #expect(engine.failures.isDisjoint(with: knownSocketSwitchFindings))
  }
}
