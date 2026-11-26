import FuzzCore
import HypervisorFuzz
import Testing

/// Every property the SVM oracle checks must hold on every input. The
/// `exception-target-register-nonzero` finding was fixed in `tarwin-hv`:
/// an exception record now carries zero in the target-register word and
/// `encodeExit` refuses a non-MMIO/non-system-register record that does not.
@Test func svmSeedExitsReachEveryDecoder() {
  let engine = FuzzEngine<SVMExitFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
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
}

@Test func mutatedSVMExitsStayExactOrFailClosed() {
  var engine = FuzzEngine<SVMExitFuzz>(seed: 0x7376_6d65_7869)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 8_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !SVMExitFuzz.evaluate(input).failures.isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(SVMExitFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
