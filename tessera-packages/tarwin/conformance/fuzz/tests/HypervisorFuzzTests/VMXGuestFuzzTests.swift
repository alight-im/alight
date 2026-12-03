import FuzzCore
import HypervisorFuzz
import Testing

/// Defects in `tarwin-hv` this harness found and that package has not
/// fixed; `README.md` has one row for each. A failure outside this set, or
/// one of these no longer occurring, fails the tests below.
private let openFindings: Set<String> = [
  "entry-injects-blocked-nmi", "entry-invalid-interruptibility", "guest-record-misaligned",
  "wrote-outside-save-area",
]

@Test func aGuestRunsAndEveryKindOfExitIsReached() {
  let engine = FuzzEngine<VMXGuestFuzz>(seed: 1)
  #expect(engine.failures.isSubset(of: openFindings), "\(engine.failures.sorted())")
  for edge in [
    "outcome:preempted", "outcome:incomplete", "outcome:failed", "outcome:exit:wait",
    "outcome:exit:portIo", "outcome:exit:mmio", "outcome:exit:hypercall", "outcome:exit:shutdown",
    "outcome:exit:exception", "mmio:store", "mmio:load", "inject:0", "inject:2", "inject:3",
    "emulated:completed", "emulated:faulted", "vectoring:2", "apic:x2apic", "start:long",
    "start:pae", "record:12", "record:32", "record:64", "vmm:init",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func noGuestOrVMMMakesTheKernelLoadStateTheProcessorRefuses() {
  var engine = FuzzEngine<VMXGuestFuzz>(seed: 0x766d_7867)
  engine.run(iterations: 30_000)
  let unexpected = engine.failures.subtracting(openFindings)
  #expect(unexpected.isEmpty, "\(unexpected.sorted())")
  for input in engine.counterexampleInputs {
    let failures = VMXGuestFuzz.evaluate(input).failures
    if !failures.isSubset(of: openFindings) {
      Issue.record("counterexample \(fuzzHex(input)) -> \(failures.sorted())")
    }
  }
  #expect(engine.corpusEntryCount > VMXGuestFuzz.seeds().count)
  withKnownIssue("open findings in tarwin-hv") {
    #expect(engine.failures.isDisjoint(with: openFindings))
  }
}
