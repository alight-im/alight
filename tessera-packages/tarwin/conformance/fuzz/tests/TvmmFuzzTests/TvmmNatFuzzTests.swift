import FuzzCore
import Testing
import TvmmFuzz

/// Failures the package under test is known to have; see "Open findings"
/// in the README. Everything else must hold.
private let knownNat: Set<String> = ["frame-longer-than-asked", "frame-from-guest-address"]

@Test func seedGuestsAndHostsAreJudgedOnBothSidesOfTheNat() {
  let engine = FuzzEngine<TvmmNatFuzz>(seed: 1)
  #expect(engine.failures.subtracting(knownNat).isEmpty, "\(engine.failures.sorted())")
  // Connections opened, answered, refused, reset, closed from either side
  // and timed out; bytes carried both ways; datagrams, echoes, leases and
  // address resolution answered; fragments toward the guest.
  for edge in [
    "open:sound", "stream:established", "frame:answer:true", "frame:answer:false",
    "frame:answer-again", "data:sound:true", "frame:data", "frame:data-again", "frame:finish",
    "finish", "frame:reset", "frame:window-shut", "send:none", "send:gone", "receive:failed",
    "receive:end", "host:full", "connect:routed", "datagram:sound", "datagram:udp:routed",
    "frame:datagram:viewed", "frame:datagram:direct", "frame:fragment", "host-datagram:sound",
    "echo:sound:local", "echo:sound:host", "frame:echo:host", "resolution:sound",
    "lease:sound:offer", "lease:sound:acknowledged", "frame:lease:6", "close:datagram", "reset",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostileGuestsAndHostsNeverMoveTheNatOffWhatWasSent() {
  var engine = FuzzEngine<TvmmNatFuzz>(seed: 0x6e61_7421)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  let failures = engine.failures.subtracting(knownNat)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !TvmmNatFuzz.evaluate(input).failures.subtracting(knownNat).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(TvmmNatFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("open findings in tvmm") {
    #expect(engine.failures.isDisjoint(with: knownNat))
  }
}
