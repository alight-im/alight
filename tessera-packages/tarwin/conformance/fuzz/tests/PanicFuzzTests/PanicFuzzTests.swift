import FuzzCore
import PanicFuzz
import Testing

/// Defects the harness has found in the kernel that are not yet fixed there.
/// Each is still reported by `tarwin-fuzz` and still fails the target's
/// health; listing one here keeps every other property enforced meanwhile,
/// and the test fails again the moment the defect is gone, so the entry
/// cannot outlive it.
///
/// `watchdog-range-overflows`: an accepted watchdog table whose period times
/// its largest count is more nanoseconds than 64 bits hold makes
/// `ChipsetWatchdog.maximumTimeoutNanoseconds` overflow, which traps.
let openFindings: Set<String> = ["watchdog-range-overflows"]

@Test func soundInputsAreServedAndDamagedOnesRefused() {
  let engine = FuzzEngine<PanicFuzz>(seed: 1)
  #expect(engine.failures.subtracting(openFindings).isEmpty, "\(engine.failures.sorted())")
  withKnownIssue("open findings in tarwin-panic") {
    #expect(engine.failures.isDisjoint(with: openFindings))
  }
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
  #expect(engine.failures.subtracting(openFindings).isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    let failures = PanicFuzz.evaluate(input).failures
    if !failures.isSubset(of: openFindings) {
      Issue.record("counterexample \(fuzzHex(input)) -> \(failures.sorted())")
    }
  }
  #expect(engine.corpusEntryCount > FuzzEngine<PanicFuzz>(seed: 1).corpusEntryCount)
}
