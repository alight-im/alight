import FuzzCore
import HardeningFuzz
import Testing

@Test func permittedEntriesAreStoredAndForbiddenOnesNeverAre() {
  let engine = FuzzEngine<HardeningFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  // Each architecture has entries the gate stores and entries it refuses,
  // and the gate reports each way a pass can end.
  for architecture in 0..<3 {
    for decision in ["true", "false"] {
      #expect(
        engine.knownEdges.contains { $0.hasPrefix("entry:\(architecture):\(decision):leaf") },
        "\(architecture) \(decision)")
    }
    #expect(engine.knownEdges.contains { $0.hasPrefix("entry:\(architecture):true:table") })
    #expect(engine.knownEdges.contains { $0.hasPrefix("entry:\(architecture):false:table") })
  }
  for outcome in ["written", "invalid", "aliasOpenFailed", "writeFailed", "aliasCloseFailed"] {
    #expect(engine.knownEdges.contains("entry:gate:\(outcome)"), "\(outcome)")
  }
  #expect(engine.knownEdges.contains { $0.hasPrefix("sequence:poisoned:busy") })
  for edge in ["update:narrow", "update:widen", "update:same"] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  for outcome in ["copied", "invalidRange", "openFailed", "copyFailed"] {
    #expect(engine.knownEdges.contains { $0.hasPrefix("copy:") && $0.hasSuffix(":\(outcome)") }, "\(outcome)")
  }
  #expect(engine.knownEdges.contains("copy:nested:busy"))
  #expect(engine.knownEdges.contains { $0.hasPrefix("boot:cpus:") && $0.hasSuffix(":true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("boot:missing:") })
  // Producer authority, speculative policy and guard installation all reach
  // accepted and refused outcomes rather than only the easiest refusal.
  #expect(engine.knownEdges.contains("policy:exec:initial:true:change:false"))
  #expect(engine.knownEdges.contains("policy:exec:initial:false:change:true"))
  #expect(engine.knownEdges.contains { $0.hasPrefix("policy:spec:complete:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("policy:spec:complete:false") })
  #expect(engine.knownEdges.contains("policy:spec:index:true"))
  #expect(engine.knownEdges.contains("policy:spec:index:false"))
  #expect(engine.knownEdges.contains { $0.hasPrefix("policy:guard:attempts:") && $0.contains("success:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("policy:guard:attempts:") && $0.contains("success:false") })
  // Mitigation tables match exact and wildcard rows in every architecture,
  // use the first row, bind the train, and close at their fixed capacity.
  #expect(engine.knownEdges.contains("mitigation:rows:1:cpu:1:match:0"))
  #expect(engine.knownEdges.contains("mitigation:rows:2:cpu:1:match:1"))
  #expect(engine.knownEdges.contains("mitigation:rows:1:cpu:0:match:0"))
  #expect(engine.knownEdges.contains("mitigation:rows:1:cpu:2:match:0"))
  #expect(engine.knownEdges.contains("mitigation:rows:0:cpu:0:match:-1"))
  #expect(engine.knownEdges.contains("mitigation:train:false:bound:false"))
  #expect(engine.knownEdges.contains("mitigation:capacity:64"))
}

@Test func noMutatedEntryRangeOrEvidenceGetsPastAGate() {
  var engine = FuzzEngine<HardeningFuzz>(seed: 0x6861_7264)
  engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(HardeningFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > FuzzEngine<HardeningFuzz>(seed: 1).corpusEntryCount)
}
