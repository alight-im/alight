import FuzzCore
import PowerFuzz
import Testing

@Test func powerWakeSeedsExposeNoDefects() {
  for seed in PowerWakeFuzz.seeds() {
    let evaluation = PowerWakeFuzz.evaluate(seed)
    #expect(evaluation.failures.isEmpty)
  }
}

@Test func powerWakeLifecycleReachesExpiryRevocationAndPaging() {
  var sawExpiry = false
  var sawRevoke = false
  var sawPaging = false
  for seed in PowerWakeFuzz.seeds() {
    let evaluation = PowerWakeFuzz.evaluate(seed)
    sawExpiry = sawExpiry || evaluation.edges.contains("expire:some")
    sawRevoke = sawRevoke || evaluation.edges.contains("revoke:success")
    sawPaging = sawPaging || evaluation.edges.contains("page:read")
  }
  #expect(sawExpiry)
  #expect(sawRevoke)
  #expect(sawPaging)
}

@Test func powerWakeHostileArgumentsAreCoveredWithoutDefects() {
  var sawUnentitled = false
  var sawZeroIdentifier = false
  var sawMalformedBuckets = false
  for seed in PowerWakeFuzz.seeds() {
    let evaluation = PowerWakeFuzz.evaluate(seed)
    sawUnentitled = sawUnentitled || evaluation.edges.contains("acquire:no-entitlement")
    sawZeroIdentifier = sawZeroIdentifier || evaluation.edges.contains("release:rejected")
    sawMalformedBuckets = sawMalformedBuckets
      || evaluation.edges.contains("init:malformed-buckets-refused")
  }
  #expect(sawUnentitled)
  #expect(sawZeroIdentifier)
  #expect(sawMalformedBuckets)
}

@Test func powerWakeRunIsDeterministicAndHealthy() {
  var first = FuzzEngine<PowerWakeFuzz>(seed: 0x706f_7765_72)
  var second = FuzzEngine<PowerWakeFuzz>(seed: 0x706f_7765_72)
  first.run(iterations: 1_500)
  second.run(iterations: 1_500)
  #expect(first.corpus == second.corpus)
  #expect(first.knownEdges == second.knownEdges)
  #expect(first.counterexamples == 0)
  #expect(first.failures.isEmpty)
  #expect(first.healthy)
}
