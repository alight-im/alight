import FuzzCore
import MemoryFuzz
import Testing

@Test func memoryCallSeedsPreserveTheObjectByteModel() {
  let engine = FuzzEngine<MemoryCallFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "create", "write", "read", "resize", "slice", "map", "protect", "unmap",
    "malformed:arity", "malformed:handle-zero", "resize:nonresizable-refused",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func mutatedMemoryCallSequencesKeepSnapshotAndResizeSemantics() {
  var engine = FuzzEngine<MemoryCallFuzz>(seed: 0x6d65_6d6f_7279_6675)
  engine.run(iterations: 2_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(MemoryCallFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > 0)
}
