import FuzzCore
import InputFuzz
import Testing

/// Failures the package under test is known to have; see "Open findings"
/// in the README. Everything else must hold.
private let knownHid: Set<String> = ["field-usages-differ"]
private let knownRing: Set<String> = []

@Test func seedDescriptorsReadAsTheClassDefinitionSays() {
  let engine = FuzzEngine<HidFuzz>(seed: 1)
  #expect(engine.failures.subtracting(knownHid).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "model:sound", "model:malformed:truncated", "model:malformed:mixed-ids",
    "model:malformed:unclosed-collection", "model:malformed:pop", "kind:keyboard", "kind:touchpad",
    "report:accepted:input", "report:accepted:feature", "report:truncated", "report:unknownReport",
    "element:signed:true", "element:null", "control:array", "set:stored", "set:no-control",
    "usages:mixed",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostileDescriptorsAndReportsStayInsideTheirBytes() {
  var engine = FuzzEngine<HidFuzz>(seed: 0x6869_6421)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  let failures = engine.failures.subtracting(knownHid)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !HidFuzz.evaluate(input).failures.subtracting(knownHid).isEmpty {
    Issue.record("counterexample \(fuzzHex(input)) -> \(HidFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("open finding in drivers/input") {
    #expect(engine.failures.isDisjoint(with: knownHid))
  }
}

@Test func seedRunsReachTheInputServiceWholeOrNotAtAll() {
  let engine = FuzzEngine<InputRingFuzz>(seed: 1)
  #expect(engine.failures.subtracting(knownRing).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:records", "outcome:stream", "outcome:device", "discarded", "discarded:unclean", "held",
    "dropped:size", "dropped:ring", "event:0:loss:true", "mode:selected", "mode:notNeeded",
    "received:delivered", "received:truncated", "send:passed", "send:refused", "read:undeclared",
    "read:returned", "read:failed", "reselect",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostileProducersAndDevicesNeverCompleteAReport() {
  var engine = FuzzEngine<InputRingFuzz>(seed: 0x7269_6e67)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  let failures = engine.failures.subtracting(knownRing)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !InputRingFuzz.evaluate(input).failures.subtracting(knownRing).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(InputRingFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
