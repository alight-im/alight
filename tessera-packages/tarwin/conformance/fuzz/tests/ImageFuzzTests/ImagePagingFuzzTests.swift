import FuzzCore
import ImageFuzz
import Testing

@Test func referenceVectorPagesVerifyAndHostileProofsPoisonThem() {
  let engine = FuzzEngine<ImagePagingFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "integrity:geometry:true", "integrity:geometry:false", "integrity:root:0", "integrity:root:1",
    "integrity:accept:0:true", "integrity:accept:0:false", "integrity:accept:1:false",
    "integrity:accept:2:false", "integrity:accept:3:false", "integrity:accept:4:false",
    "integrity:accept:5:false", "integrity:accept:6:false", "integrity:accept:7:false",
    "integrity:accept-wrong-chunk:false", "integrity:verified:true", "integrity:poisoned:true",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  for edge in [
    "sealed:result:prepared", "sealed:result:invalidated(TarwinSecurity.NativeCodeTerminationCause.codeSignatureInvalid)",
    "sealed:result:alreadyInvalid", "sealed:result:nil", "sealed:invalid:true",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func mutatedProofSchedulesNeverPublishATamperedCodePage() {
  var engine = FuzzEngine<ImagePagingFuzz>(seed: 0x7061_6765)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(ImagePagingFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
