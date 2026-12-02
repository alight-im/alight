import FileSystemFuzz
import FuzzCore
import Testing

@Test func intactVolumesMountAndTamperedPinnedOnesAreRefusedOrFail() {
  let engine = FuzzEngine<FileSystemFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for outcome in [
    "request-accepted", "reply-accepted", "entry-accepted", "statistics-accepted", "pinned-mounted",
    "pinned-refused", "mounted-intact", "archive-accepted", "fat-accepted", "fat-refused",
  ] {
    #expect(engine.knownEdges.contains("outcome:" + outcome), "\(outcome)")
  }
  // The valid archive and FAT volume are walked down to files and links.
  #expect(engine.knownEdges.contains("walk:directory"))
  #expect(engine.knownEdges.contains("walk:symlink"))
  #expect(engine.knownEdges.contains("walk:file:empty:false"))
}

@Test func tamperedMediaNeverChangesAnAnswerOfAPinnedMount() {
  var engine = FuzzEngine<FileSystemFuzz>(seed: 0x7472_6673)
  engine.run(iterations: 500)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(FileSystemFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > FileSystemFuzz.seeds().count)
  for outcome in ["request-refused", "entry-refused", "archive-refused"] {
    #expect(engine.knownEdges.contains("outcome:" + outcome), "\(outcome)")
  }
}
