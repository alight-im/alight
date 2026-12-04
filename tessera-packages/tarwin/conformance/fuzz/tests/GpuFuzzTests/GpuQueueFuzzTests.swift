import FuzzCore
import GpuFuzz
import Testing

@Test func queueSeedsReachValidFullMalformedAndCorruptClasses() {
  let engine = FuzzEngine<GpuQueueFuzz>(seed: 1)
  for edge in [
    "write:written", "write:full", "read:copied", "write:malformed", "read:malformed",
    "positions:corrupt-6", "slot:corrupted",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
}

@Test func queueScriptsKeepHostileSharedMemoryOutOfOrderingEvidence() {
  var engine = FuzzEngine<GpuQueueFuzz>(seed: 0x6770_7571_7565_6575)
  engine.run(iterations: 30_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record(
      "counterexample \(fuzzHex(input).prefix(4200)) -> \(GpuQueueFuzz.evaluate(input).failures.sorted())"
    )
  }
  #expect(engine.corpusEntryCount > GpuQueueFuzz.seeds().count)
}
