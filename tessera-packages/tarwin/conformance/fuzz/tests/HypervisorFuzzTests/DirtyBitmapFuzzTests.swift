import FuzzCore
import Testing
import HypervisorFuzz

@Test func dirtyBitmapSeedsReachValidAndInvalidGeometry() {
  let engine = FuzzEngine<DirtyBitmapFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:mark", "outcome:collect", "outcome:retry", "mark:geometry:false:true",
    "mark:geometry:false:false", "collect:geometry:false:true", "retry:true:true:true:true:false",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func mutatedDirtyBitmapGeometryStaysExact() {
  var engine = FuzzEngine<DirtyBitmapFuzz>(seed: 0xd17e_79b1_7a)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 10_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(DirtyBitmapFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}
