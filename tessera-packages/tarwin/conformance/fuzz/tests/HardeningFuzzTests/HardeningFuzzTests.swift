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
