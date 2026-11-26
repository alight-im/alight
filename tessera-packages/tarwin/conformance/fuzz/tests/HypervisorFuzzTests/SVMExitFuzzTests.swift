import FuzzCore
import HypervisorFuzz
import Testing

/// `tarwin-hv` currently publishes an exception's error code in the exit
/// record's target-register word as well as its data/address fields; see
/// "Open findings" in the README. Everything else the SVM oracle checks must
/// hold on every input.
private let knownSVM: Set<String> = ["exception-target-register-nonzero"]

@Test func svmSeedExitsReachEveryDecoderAndOnlyTheKnownDefectIsOpen() {
  let engine = FuzzEngine<SVMExitFuzz>(seed: 1)
  #expect(engine.failures.subtracting(knownSVM).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:port-accepted", "outcome:port-refused", "port:width:1:count:1",
    "port:width:2:count:1", "port:width:4:count:1", "port:width:1:count:3",
    "outcome:classification:vmmcall", "outcome:classification:nested-page-fault",
    "outcome:classification:avic-incomplete-ipi",
    "outcome:run:4", "run:invalid:true", "fetch:count:2:stored-high:0",
    "fetch:count:2:stored-high:1",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  withKnownIssue("open finding in tarwin-hv") {
    #expect(engine.failures.isDisjoint(with: knownSVM))
  }
}

@Test func mutatedSVMExitsStayExactOrFailClosed() {
  var engine = FuzzEngine<SVMExitFuzz>(seed: 0x7376_6d65_7869)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 8_000)
  let failures = engine.failures.subtracting(knownSVM)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !SVMExitFuzz.evaluate(input).failures.subtracting(knownSVM).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(SVMExitFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("open finding in tarwin-hv") {
    #expect(engine.failures.isDisjoint(with: knownSVM))
  }
}
