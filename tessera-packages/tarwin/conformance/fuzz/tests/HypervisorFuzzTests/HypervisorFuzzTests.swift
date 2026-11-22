import FuzzCore
import HypervisorFuzz
import Testing

@Test func validMachineCallsRunAndRefusedOnesLeaveTheCallerUntouched() {
  let engine = FuzzEngine<HypervisorFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for outcome in [
    "call-completed", "call-failed", "call-refused", "port-accepted", "port-refused",
    "arm-mmio-accepted", "arm-mmio-refused", "rv-mmio-accepted", "x64-mmio-accepted", "ranges",
  ] {
    #expect(engine.knownEdges.contains("outcome:" + outcome), "\(outcome)")
  }
  // Every one of the nine calls completes for a caller holding the rights.
  for call in 0..<9 {
    #expect(engine.knownEdges.contains { $0.hasPrefix("call:\(call):call-completed") }, "call \(call)")
  }
  // Each hypercall instruction is recognised.
  for kind in ["hvc", "vmcall", "vmmcall", "sbiEcall"] {
    #expect(engine.knownEdges.contains("hypercall:\(kind)"), "\(kind)")
  }
}

@Test func mutatedMachineCallsNeverReachAnObjectTheyMayNotUse() {
  var engine = FuzzEngine<HypervisorFuzz>(seed: 0x6876_6361_6c6c)
  engine.run(iterations: 40_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(HypervisorFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > HypervisorFuzz.seeds().count)
}
