import FuzzCore
import ProbeFuzz
import Testing

@Test func soundProbesAreServedAndHostileOnesRefused() {
  let engine = FuzzEngine<ProbeFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for edge in [
    // Manifests: the limits of section 32 and each way of not matching.
    "outcome:manifest:accepted", "manifest:refused:manifest-over-instruction-limit",
    "manifest:refused:manifest-map-over-capacity", "manifest:refused:manifest-wrong-target",
    "manifest:refused:manifest-not-canonical",
    // Images: accepted on each architecture, refused when changed.
    "image:accepted:aarch64:canonical", "image:accepted:x64:canonical",
    "image:accepted:rv64:canonical", "image:refused:entry", "image:refused:damaged",
    "image:signing-input",
    // Attachment: each rule of section 27.4 refuses on its own.
    "outcome:attach:attached", "attach:refused:resource", "attach:refused:network",
    "attach:refused:network-spurious",
    "attach:refused:hook", "attach:refused:cost", "attach:refused:maps", "attach:refused:quota",
    "attach:refused:pin",
    "attach:refused:verify", "attach:refused:publish", "attach:hit:budget", "attach:hit:verdict",
    "attach:hit:completed:true", "attach:hit:completed:false",
    // Helpers: every kind of wrong argument faults and fails the hit.
    "elements:refused:map", "elements:refused:width", "elements:refused:element",
    "elements:refused:offset", "elements:refused:cpu", "elements:filter-load:served",
    "elements:filter-store-faulted", "helpers:cpu-outside-table",
    "helpers:hit:clean", "helpers:hit:faulted", "hash:insert:added", "hash:insert:replaced",
    "hash:insert:full:true", "hash:erase:true", "hash:erase:false", "hash:filter-lookup:true",
    "hash:refused:map",
    "hash:refused:filter", "ring:emit:written:true", "ring:emit:dropped:full",
    "ring:emit:dropped:hostile", "ring:emit:refused:words", "ring:emit:refused:map",
    "ring:emit:refused:filter", "ring:step:progress", "ring:step:empty",
    "ring:step:backpressure", "ring:step:invalid",
    // Hits: each result, and each verdict where section 27.3 allows it.
    "hits:inactive:observer", "hits:wrong-hook:observer", "hits:budget:observer",
    "hits:invalid-verdict:observer", "hits:completed:observer", "hits:completed:packet",
    "hits:completed:endpoint", "hits:invalid-verdict:packet", "hits:invalid-verdict:endpoint",
    "hits:verdict:pass", "hits:verdict:drop", "hits:verdict:redirect", "hits:verdict:mark",
    "hits:verdict:none", "hits:packet:pass", "hits:packet:drop", "hits:packet:steer",
    "hits:endpoint:true", "hits:endpoint:false", "hits:drain:true", "hits:arm:false",
    // Bounds.
    "bounds:packet:short", "bounds:packet:width", "bounds:packet:observer",
    "bounds:extent:insert:kept", "bounds:extent:insert:overlaps", "bounds:extent:insert:wraps",
    "bounds:extent:insert:full", "bounds:extent:lookup:true", "bounds:cost:sequence:exact",
    "bounds:cost:sequence:over", "bounds:cost:loop:exact", "bounds:cost:loop:over",
    // Instruction meters: sparse high-bit evidence is not a smaller-prefix
    // admission, only the completed exact population admits, and counter reads
    // stay gated by per-CPU evidence inside and outside the population.
    "meter:record:new", "meter:record:duplicate", "meter:record:outside",
    "meter:population-query:0:false", "meter:population-query:1:false",
    "meter:population-query:3:true", "meter:read:true", "meter:read:false",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func noMutatedImageRequestHelperCallOrVerdictEscapesTheProbeRules() {
  var engine = FuzzEngine<ProbeFuzz>(seed: 0x7072_6f62)
  engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input)) -> \(ProbeFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > FuzzEngine<ProbeFuzz>(seed: 1).corpusEntryCount)
}
