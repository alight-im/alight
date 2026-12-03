import FirmwareFuzz
import FuzzCore
import Testing

/// Failures the package under test is known to have; see "Open findings"
/// in the README. Everything else must hold.
private let knownAcpi: Set<String> = []
private let knownPci: Set<String> = ["access-outside-configuration-space"]

@Test func seedProgramsAgreeWithTheModelAndHostileTablesStayBounded() {
  let engine = FuzzEngine<AcpiFuzz>(seed: 1)
  #expect(engine.failures.subtracting(knownAcpi).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:program", "outcome:raw", "outcome:patched", "outcome:resources", "integers:32",
    "integers:64", "run1:returned", "load:loaded", "load:badTable", "method:returned",
    "method:budget", "method:depth", "resources:refused",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func mutatedDefinitionBlocksNeverEscapeTheirLimits() {
  var engine = FuzzEngine<AcpiFuzz>(seed: 0x6163_7069)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 3_000)
  let failures = engine.failures.subtracting(knownAcpi)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !AcpiFuzz.evaluate(input).failures.subtracting(knownAcpi).isEmpty {
    Issue.record("counterexample \(fuzzHex(input)) -> \(AcpiFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}

@Test func seedFunctionsAreProbedInsideTheirOwnConfigurationSpace() {
  let engine = FuzzEngine<PciConfigFuzz>(seed: 1)
  #expect(engine.failures.subtracting(knownPci).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:probe", "outcome:groups", "header:0", "header:1", "header:2", "apertures:0",
    "apertures:2", "acs:present", "unstable", "port:rootPort", "groups:1", "groups:3",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostileFunctionsNeverMoveEnumerationOffItsRegisters() {
  var engine = FuzzEngine<PciConfigFuzz>(seed: 0x7063_6921)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 5_000)
  let failures = engine.failures.subtracting(knownPci)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !PciConfigFuzz.evaluate(input).failures.subtracting(knownPci).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(PciConfigFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("open findings in tarwin-device") {
    #expect(engine.failures.isDisjoint(with: knownPci))
  }
}
