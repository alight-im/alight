import FuzzCore
import Testing
import TvmmFuzz

/// Failures the package under test is known to have; see "Open findings"
/// in the README. Everything else must hold.
private let known: Set<String> = []

@Test func seedGuestsAreJudgedOnEverySurface() {
  let engine = FuzzEngine<TvmmBlockFuzz>(seed: 1)
  #expect(engine.failures.subtracting(known).isEmpty, "\(engine.failures.sorted())")
  // Requests served, refused, delayed and failed by the host; a driver
  // refused and accepted; registers decoded, holes and invalid accesses.
  for edge in [
    "request:read:0", "request:write:0", "request:flush:0", "request:discard:0",
    "request:zeroes:0", "request:read-outside:1", "request:write-read-only:1",
    "request:unknown-type:2", "request:flush-unoffered:2", "request:read:wait",
    "request:read:1", "bring-up:true:2:true", "bring-up:true:1:false", "bring-up:false:1:false",
    "remove:true", "remove:false", "kick:hole", "kick:failure", "bar-read:none:invalid",
    "config-read:refused", "resume:true",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostileGuestsNeverMoveTheDeviceOffItsQueuesAndRequests() {
  var engine = FuzzEngine<TvmmBlockFuzz>(seed: 0x7476_6d6d)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  let failures = engine.failures.subtracting(known)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !TvmmBlockFuzz.evaluate(input).failures.subtracting(known).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(TvmmBlockFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
