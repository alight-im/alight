import BootFuzz
import FuzzCore
import Testing

@Test func soundHandoffsAreTakenAndEachMalformedOneIsRefused() {
  let engine = FuzzEngine<BootFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for outcome in [
    "outcome:block:accepted", "outcome:block:refused", "outcome:handoff:accepted",
    "outcome:handoff:refused", "outcome:tree:walked", "outcome:tree:refused",
    "outcome:banks:staged", "outcome:banks:refused", "outcome:slots:accepted",
    "outcome:slots:refused", "slots:encoded",
  ] {
    #expect(reached.contains(outcome), "seeds do not reach \(outcome)")
  }
  // Each rule of Appendix A.1 is refused for its own reason, and each kind of
  // refusal of the other surfaces is reached.
  for prefix in [
    "block:refused:placement", "block:refused:length", "block:refused:block-accepted-bad-header",
    "block:refused:block-accepted-reserved-bytes", "block:refused:block-accepted-bad-slot",
    "block:refused:block-accepted-bad-train", "block:refused:block-accepted-no-memory-map",
    "block:refused:block-accepted-bad-boot-set", "block:refused:reader-rule",
    "tree:refused:header", "tree:refused:inside", "tree:walked:damagedfalse",
    "banks:refused:sinktrue", "banks:refused:sinkfalse:plainfalse", "banks:staged:banks2",
    "slots:refused:length", "slots:refused:damaged", "slots:refused:field", "slots:chosen:0",
    "slots:chosen:1", "slots:chosen:2", "slots:boot-set:true:true", "slots:boot-set:false:false",
    "slots:train:true", "slots:train:false",
  ] {
    #expect(reached.contains { $0.hasPrefix(prefix) }, "seeds do not reach \(prefix)")
  }
}

@Test func noMutatedBlockMapTreeOrSlotVariableGetsPastTheBootChecks() {
  var engine = FuzzEngine<BootFuzz>(seed: 0x626f_6f74)
  let seeded = engine.corpusEntryCount
  _ = engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
  #expect(engine.corpusEntryCount > seeded)
}
