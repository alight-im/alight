import FuzzCore
import SyscallEntryFuzz
import Testing

@Test func wellFormedCallsResumeOnEveryArchitectureAndStrayOnesTerminate() {
  let engine = FuzzEngine<SyscallEntryFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for isa in 0..<3 {
    for outcome in ["resume", "stop", "terminate"] {
      #expect(engine.knownEdges.contains("outcome:\(isa):\(outcome)"), "\(isa) \(outcome)")
    }
  }
  #expect(engine.knownEdges.contains("outcome:0:other"))
  #expect(engine.knownEdges.contains("outcome:2:other"))
  for refusal in ["none", "unassigned", "scratch", "block-range", "block-fault"] {
    #expect(engine.knownEdges.contains { $0.hasSuffix("refusal:" + refusal) }, "\(refusal)")
  }
}

@Test func mutatedTrapFramesNeverReachAHandlerPastAGate() {
  var engine = FuzzEngine<SyscallEntryFuzz>(seed: 0x73_7973_6361_6c6c)
  engine.run(iterations: 40_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(SyscallEntryFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > 0)
}
