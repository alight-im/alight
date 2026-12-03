import FuzzCore
import PanicFuzz
import Testing

@Test func soundInputsAreServedAndDamagedOnesRefused() {
  let engine = FuzzEngine<PanicFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:cause:accepted", "outcome:cause:refused", "watchdog:accepted", "recovery:none",
    "backtrace:crossed", "recovery:erase:begun",
    "recovery:erase:credentialNotConfirmed", "recovery:erase:busy",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  for refusal in ["damaged", "disabled", "unsupportedInstruction", "tooManyInstructions", "incomplete"] {
    #expect(engine.knownEdges.contains { $0.hasPrefix("watchdog:refused:\(refusal)") }, "\(refusal)")
  }
  for refusal in [
    "notASystemSlot", "signatureInvalid", "belowRollbackVersion", "wrongTarget", "slotDamaged", "busy",
  ] {
    #expect(engine.knownEdges.contains { $0.hasPrefix("recovery:refused:") && $0.hasSuffix(refusal) }, "\(refusal)")
  }
  // The panic sequence is reached as owner, from a second failure on the
  // same CPU, and from another CPU failing at the same time.
  #expect(engine.knownEdges.contains { $0.hasPrefix("sequence:role:owner") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("sequence:second:nested") })
  #expect(engine.knownEdges.contains("sequence:second:parked"))
  #expect(engine.knownEdges.contains { $0.hasPrefix("capture:seal:3:true") })
}

@Test func noMutatedRecordTableStackOrMachineBreaksThePanicPath() {
  var engine = FuzzEngine<PanicFuzz>(seed: 0x7061_6e69)
  engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input)) -> \(PanicFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > FuzzEngine<PanicFuzz>(seed: 1).corpusEntryCount)
}
