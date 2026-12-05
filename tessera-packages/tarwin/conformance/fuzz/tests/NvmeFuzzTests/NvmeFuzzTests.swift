import FuzzCore
import NvmeFuzz
import Testing

/// Failures the package under test is known to have; see "Open findings"
/// in the README. Everything else must hold.
private let known: Set<String> = []

@Test func seedControllersAndRequestsAreJudgedOnEverySurface() {
  let engine = FuzzEngine<NvmeControllerFuzz>(seed: 1)
  #expect(engine.failures.subtracting(known).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:started", "outcome:refused", "start:sound", "start:lied", "lists:0", "lists:1",
    "lists:2", "prp:direct", "prp:list", "completion:ok", "completion:media", "poll:device",
    "poll:protocolFault", "shutdown:done", "shutdown:busy", "submit:read:0:accepted",
    "submit:write:0:accepted", "submit:forced:1:accepted", "submit:flush:0:accepted",
    "submit:discard:0:accepted", "submit:read:11:accepted", "submit:read:0:busy",
    "request:malformed:outside-capacity", "request:malformed:read-only",
    "request:malformed:vector-outside-grants", "request:malformed:vector-in-driver-page",
    "request:malformed:list-in-driver-page", "request:malformed:read-into-read-only-grant",
    "request:malformed:other-epoch", "request:malformed:identifier-outstanding",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  // Every way a controller can be unusable and every lie is reached.
  #expect(engine.knownEdges.count { $0.hasPrefix("start:malformed:") } >= 15)
  #expect(engine.knownEdges.count { $0.hasPrefix("lie:") } >= 12)
}

@Test func aFlippedRecordIsJudgedAsTheRequestItStates() {
  // Bit 1 of the identifier's high word flipped on the first of two reads:
  // both complete under the identifiers their records carry.
  let input = fuzzBytes(
    hex: "000000000000000000000000000000000000000000004e30082301013008230107")!
  let evaluation = NvmeControllerFuzz.evaluate(input)
  #expect(evaluation.failures.isEmpty, "\(evaluation.failures.sorted())")
  #expect(evaluation.edges.contains("completion:ok"))
}

@Test func hostileControllersAndClientsNeverMoveTheDriverOffItsGrants() {
  var engine = FuzzEngine<NvmeControllerFuzz>(seed: 0x6e76_6d65)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 8_000)
  let failures = engine.failures.subtracting(known)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !NvmeControllerFuzz.evaluate(input).failures.subtracting(known).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(NvmeControllerFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
