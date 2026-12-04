import FuzzCore
import ObjectFuzz
import Testing

@Test func objectHandleSeedsExposeNoDefects() {
  for seed in ObjectHandleFuzz.seeds() {
    #expect(ObjectHandleFuzz.evaluate(seed).failures.isEmpty)
  }
}

@Test func objectHandleSeedsReachAcceptanceAndRejectionPaths() {
  var edges: Set<String> = []
  for seed in ObjectHandleFuzz.seeds() {
    edges.formUnion(ObjectHandleFuzz.evaluate(seed).edges)
  }
  #expect(edges.contains("install:accepted"))
  #expect(edges.contains("install:refused"))
  #expect(edges.contains("check:allowed"))
  #expect(edges.contains("check:invalid"))
  #expect(edges.contains("revoke:live"))
  #expect(edges.contains("derive:allowed"))
  #expect(edges.contains("derive:refused"))
  #expect(edges.contains("kind:reserved"))
  #expect(edges.contains("index:masked"))
}

@Test func objectHandleRunIsDeterministicAndHealthy() {
  var first = FuzzEngine<ObjectHandleFuzz>(seed: 0x68616e_646c65)
  var second = FuzzEngine<ObjectHandleFuzz>(seed: 0x68616e_646c65)
  first.run(iterations: 1_500)
  second.run(iterations: 1_500)
  #expect(first.corpus == second.corpus)
  #expect(first.knownEdges == second.knownEdges)
  #expect(first.counterexamples == 0)
  #expect(first.failures.isEmpty)
  #expect(first.healthy)
}
