import FuzzCore
import GpuFuzz
import Testing

@Test func everyKindOfGpuMemoryIsAdmittedAndEveryDefectRefused() {
  let engine = FuzzEngine<GpuMemoryFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let edges = engine.knownEdges
  for operation in ["map-system", "map-device", "map-shared"] {
    for reason in ["ok", "kind", "backing", "uncharged", "beyond-allocation", "backing-unaligned", "overlap"] {
      #expect(edges.contains("\(operation):\(reason)"), "\(operation) \(reason)")
    }
  }
  for reason in [
    "facts-size", "facts-range", "object-kind", "object-identity", "device", "direction", "empty",
    "unaligned", "outside", "full",
  ] {
    #expect(edges.contains("map-system:\(reason)"), "\(reason)")
  }
  for reason in ["process", "mapping-size", "mapping-range", "permission", "disconnected"] {
    #expect(edges.contains("map-shared:\(reason)"), "\(reason)")
  }
  for reason in ["object-size", "unbound", "device"] {
    #expect(edges.contains("map-device:\(reason)"), "\(reason)")
  }
  for reason in ["drawn", "above", "wrapped"] {
    #expect(edges.contains("reserve:placed:\(reason)"), "\(reason)")
  }
  for reason in ["empty", "unaligned", "entropy", "full", "no-room"] {
    #expect(edges.contains("reserve:\(reason)"), "\(reason)")
  }
  for edge in [
    "resolve:inside", "resolve:at-base", "resolve:access", "resolve:uncovered",
    "resolve:disconnected", "unmap:true:true", "unmap:true:false", "unmap:false:false",
    "release:held:true", "release:stale:false", "register:ok", "register:overlap",
    "register:outside-cpu-window", "register:outside", "register:unaligned", "bind:ok",
    "bind:taken", "bind:object-kind", "bind:unregistered", "map-cpu:ok",
    "map-cpu:not-cpu-visible", "map-cpu:install-failed", "map-cpu:process", "map-cpu:identity",
    "unmap-cpu:live:true", "unmap-cpu:live:false", "unmap-cpu:stale:false", "unbind:true:true",
    "unbind:true:false", "unregister:true", "unregister:false", "release-charge:charged:true",
    "release-charge:charged:false", "release-charge:retired:false", "release-charge:fresh:false",
  ] {
    #expect(edges.contains(edge), "\(edge)")
  }
  #expect(edges.contains { $0.hasPrefix("drain:stopped") })
  #expect(edges.contains { $0.hasPrefix("drain:emptied") })
}

@Test func noMutatedGpuMemoryScriptGetsPastValidation() {
  var engine = FuzzEngine<GpuMemoryFuzz>(seed: 0x6770_756d)
  engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record("counterexample \(fuzzHex(input)) -> \(GpuMemoryFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > FuzzEngine<GpuMemoryFuzz>(seed: 1).corpusEntryCount)
}

/// The fixture is rebuilt for every execution and nothing leaks between two:
/// the same script gives the same behavior.
@Test func aScriptIsItsOwnReplay() {
  for seed in GpuMemoryFuzz.seeds() {
    #expect(GpuMemoryFuzz.evaluate(seed) == GpuMemoryFuzz.evaluate(seed))
  }
}
