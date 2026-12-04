import FuzzCore
import HypervisorFuzz
import Testing

@Test func systemExitSeedsReachBothArchitecturesAndDecodeExactly() {
  let engine = FuzzEngine<SystemExitFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:arm-systemRegister", "outcome:arm-wait", "outcome:arm-hypercall",
    "outcome:arm-refused", "outcome:rv-systemRegister", "outcome:rv-wait",
    "outcome:rv-hypercall", "outcome:rv-refused", "rv:cause:virtual-instruction:stval:false:pending:false",
    "rv:cause:virtual-instruction:stval:true:pending:false",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func mutatedSystemExitTrapStateStaysExactOrFailsClosed() {
  var engine = FuzzEngine<SystemExitFuzz>(seed: 0x7379_7374_7261)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 12_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !SystemExitFuzz.evaluate(input).failures.isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(SystemExitFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
