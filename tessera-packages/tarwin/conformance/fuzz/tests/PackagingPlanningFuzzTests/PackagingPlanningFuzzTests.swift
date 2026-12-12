import FuzzCore
import PackagingFuzz
import Testing

@Test func seedPlansReachSelectionDownloadAndUpdateBehavior() {
  let engine = FuzzEngine<PackagingPlanningFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for edge in [
    "outcome:release-selection", "outcome:download-planning", "outcome:update-planning",
    "selection:expected:selected", "selection:expected:architecture-unavailable",
    "selection:expected:security-floor-unavailable",
    "download:expected:planned", "download:expected:missing-whole-image",
    "download:expected:system-image-in-use",
    "update:expected:planned", "update:expected:train-not-newer",
    "update:expected:system-image-in-use",
  ] {
    #expect(reached.contains(edge), "seeds do not reach \(edge)")
  }
}

@Test func hostileReleasePlanningInputsFollowTheIndependentDecisionOracles() {
  var engine = FuzzEngine<PackagingPlanningFuzz>(seed: 0x706c_616e)
  let executions = engine.executions
  engine.run(iterations: 2_000)
  #expect(engine.executions == executions + 2_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
}
