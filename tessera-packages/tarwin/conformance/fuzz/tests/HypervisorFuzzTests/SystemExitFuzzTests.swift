import FuzzCore
import HypervisorFuzz
import Testing

/// `armSystemExit` currently decodes an MSR/MRS or WFI syndrome whose RES0
/// bits are nonzero as though they were the valid syndrome with those bits
/// removed. The harness keeps that defect visible separately from every
/// exact-decoding property; see "Open findings" in the README.
private let knownSystemExit: Set<String> = ["arm-malformed-esr-accepted"]

@Test func systemExitSeedsReachBothArchitecturesAndOnlyTheArmDefectIsOpen() {
  let engine = FuzzEngine<SystemExitFuzz>(seed: 1)
  #expect(engine.failures.subtracting(knownSystemExit).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:arm-systemRegister", "outcome:arm-wait", "outcome:arm-hypercall",
    "outcome:arm-refused", "outcome:rv-systemRegister", "outcome:rv-wait",
    "outcome:rv-hypercall", "outcome:rv-refused", "rv:cause:virtual-instruction:stval:false:pending:false",
    "rv:cause:virtual-instruction:stval:true:pending:false",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  withKnownIssue("open finding in tarwin-hv") {
    #expect(engine.failures.isDisjoint(with: knownSystemExit))
  }
}

@Test func mutatedSystemExitTrapStateStaysExactOrFailsClosed() {
  var engine = FuzzEngine<SystemExitFuzz>(seed: 0x7379_7374_7261)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 12_000)
  let failures = engine.failures.subtracting(knownSystemExit)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !SystemExitFuzz.evaluate(input).failures.subtracting(knownSystemExit).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(SystemExitFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("open finding in tarwin-hv") {
    #expect(engine.failures.isDisjoint(with: knownSystemExit))
  }
}
