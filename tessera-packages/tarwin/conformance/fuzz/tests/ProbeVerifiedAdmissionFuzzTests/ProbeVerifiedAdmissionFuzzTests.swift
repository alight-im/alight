import FuzzCore
import ProbeFuzz
import Testing

@Test func verifiedAdmissionSeedsReachAuthenticationTrustStructureStorageAndBusyOutcomes() {
  let engine = FuzzEngine<ProbeVerifiedAdmissionFuzz>(seed: 1)
  #expect(engine.failures.isEmpty)
  for edge in [
    "outcome:wire:admitted", "outcome:wire:malformedWire", "outcome:wire:signatureInvalid",
    "wire:mode:1", "wire:mode:2", "wire:mode:3", "wire:mode:4", "wire:mode:5",
    "outcome:trust:admitted", "outcome:trust:foreignDevice", "outcome:trust:signerRevoked",
    "outcome:trust:imageRevoked", "outcome:trust:trainUnavailable", "outcome:trust:trainMismatch",
    "outcome:signed:admitted", "outcome:signed:trainMismatch", "outcome:signed:malformedManifest",
    "outcome:signed:malformedImage",
    "signed:variant:hook", "signed:variant:hook-token", "signed:variant:hardening",
    "signed:variant:machine", "signed:variant:entry-pad", "signed:variant:padding",
    "signed:variant:foreign-aarch64", "signed:variant:foreign-rv64",
    "outcome:storage:admitted", "outcome:storage:malformedWire",
    "storage:adjacent:admitted", "storage:overlap:work-image",
    "outcome:busy:busy", "busy:second:wire", "busy:second:verification",
    "busy:first:admitted", "busy:first:foreignDevice",
    "busy:released:admitted", "busy:released:foreignDevice",
    "outcome:pair:admitted", "outcome:pair:malformedWire", "outcome:pair:signatureInvalid",
    "pair:mode:1", "pair:mode:2", "pair:mode:3", "pair:mode:4", "pair:mode:5",
    "pair:mode:6", "pair:mode:7",
  ] {
    #expect(engine.knownEdges.contains(edge), "seeds do not reach \(edge)")
  }
}

@Test func mutatedVerifiedAdmissionWiresStayInsideTheirAuthenticationOracle() {
  var engine = FuzzEngine<ProbeVerifiedAdmissionFuzz>(seed: 0xad4d_17)
  let seededExecutions = engine.executions
  engine.run(iterations: 32)
  #expect(engine.failures.isEmpty)
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
  #expect(engine.executions == seededExecutions + 32)
}
