import FuzzCore
import ImageFuzz
import Testing

@Test func profileImagesAreAcceptedForEveryArchitectureAndTamperedOnesRefused() {
  let engine = FuzzEngine<ImageFuzz>(seed: 1)
  // The seeds alone must reach both verdicts on every parser: a harness
  // whose valid inputs are refused would test nothing but the first check.
  for outcome in [
    "image-accepted", "image-refused", "records-accepted", "certificate-accepted",
    "der-accepted", "chain-accepted", "base64-accepted",
  ] {
    #expect(engine.knownEdges.contains("outcome:" + outcome), "\(outcome)")
  }
  for machine in [183, 62, 243] {
    #expect(engine.knownEdges.contains("machine:\(machine)"))
  }
  #expect(engine.knownEdges.contains("finalized:true"))
  #expect(engine.knownEdges.contains("records:true"))
}

@Test func mutatedImagesNeverBreakTheProfile() {
  var engine = FuzzEngine<ImageFuzz>(seed: 0x7461_7277_696e)
  engine.run(iterations: 150_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input).prefix(4200)) -> \(ImageFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > ImageFuzz.seeds().count)
  #expect(engine.knownEdges.contains("outcome:records-refused"))
  #expect(engine.knownEdges.contains("outcome:der-refused"))
  #expect(engine.knownEdges.contains("outcome:base64-refused"))
}
