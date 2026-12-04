import FuzzCore
import IpcFuzz
import Testing

@Test func channelWireSeedsExposeNoDefects() {
  for seed in ChannelWireFuzz.seeds() {
    let evaluation = ChannelWireFuzz.evaluate(seed)
    #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(evaluation.failures)"))
  }
}

@Test func channelWireSeedsReachHostileAndAcceptedPaths() {
  var sawAccepted = false
  var sawInvalidBatch = false
  var sawOversizedBatch = false
  var sawConsumed = false
  var sawRejected = false
  var sawEmpty = false
  for seed in ChannelWireFuzz.seeds() {
    let evaluation = ChannelWireFuzz.evaluate(seed)
    sawAccepted = sawAccepted || evaluation.edges.contains("write:accepted")
    sawInvalidBatch = sawInvalidBatch || evaluation.edges.contains("write:batch-invalid")
    sawOversizedBatch = sawOversizedBatch || evaluation.edges.contains("write:batch-oversized")
    sawConsumed = sawConsumed || evaluation.edges.contains("read:consumed")
    sawRejected = sawRejected || evaluation.edges.contains("read:rejected")
    sawEmpty = sawEmpty || evaluation.edges.contains("read:empty")
  }
  #expect(sawAccepted)
  #expect(sawInvalidBatch)
  #expect(sawOversizedBatch)
  #expect(sawConsumed)
  #expect(sawRejected)
  #expect(sawEmpty)
}

@Test func channelWireMutatedSeedsExposeNoDefects() {
  // Deterministic mutation walk: every seed mutated by every mutation kind
  // must still satisfy every property, however hostile the script becomes.
  var random = FuzzRandom(seed: 0x6368_616e_6e65_6c21)
  var checked = 0
  for seed in ChannelWireFuzz.seeds() {
    for mutation in FuzzMutation.allCases {
      var bytes = seed
      mutate(&bytes, mutation, other: seed, limit: ChannelWireFuzz.maximumInputBytes, random: &random)
      let evaluation = ChannelWireFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(mutation): \(evaluation.failures)"))
      checked += 1
    }
  }
  #expect(checked > 0)
}
