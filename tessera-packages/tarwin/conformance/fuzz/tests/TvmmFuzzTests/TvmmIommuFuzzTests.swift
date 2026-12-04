import FuzzCore
import Testing
import TvmmFuzz

/// Open findings (README): defects of tvmm this target reports.
private let known: Set<String> = []

@Test func seedGuestsAreJudgedFromAttachToFault() {
  let engine = FuzzEngine<TvmmIommuFuzz>(seed: 1)
  #expect(engine.failures.subtracting(known).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "attach:done:changed", "attach:done:same", "attach:refused:6", "attach:refused:4",
    "attach:unsound:0", "attach:unserved", "detach:done:changed", "map:done:changed",
    "unmap:done:changed", "unmap:done:same", "raw:unsound:0", "probe:0", "probe:6",
    "event:unused", "fault:true", "fault:false", "fault:malformed", "post:24:0", "post:24:2",
    "driver-ok:late:held", "driver-ok:late:nothing",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  // Every way a request is refused or left to the device is reached.
  for prefix in [
    "map:refused:", "unmap:refused:", "detach:refused:", "attach:refused-by-choice:",
    "unmap:refused-by-choice:", "event:fault:", "bring-up:true:true:", "bring-up:false:",
  ] {
    #expect(engine.knownEdges.contains { $0.hasPrefix(prefix) }, "\(prefix)")
  }
}

@Test func hostileGuestsNeverGiveAnEndpointMoreThanTheMachineAllows() {
  var engine = FuzzEngine<TvmmIommuFuzz>(seed: 0x696f_6d75)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 8_000)
  #expect(engine.failures.subtracting(known).isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs
  where !TvmmIommuFuzz.evaluate(input).failures.subtracting(known).isEmpty {
    Issue.record("counterexample \(fuzzHex(input)) -> \(TvmmIommuFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
