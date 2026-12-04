import BlockFuzz
import FuzzCore
import Testing

@Test func blockSeedsExposeNoDefects() {
  for seed in BlockFuzz.seeds() {
    let evaluation = BlockFuzz.evaluate(seed)
    #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(evaluation.failures)"))
  }
}

@Test func blockSeedsReachSchedulerAndWireSurfaces() {
  var sawWire = false
  var sawEnqueue = false
  var sawDispatch = false
  var sawCompletion = false
  var sawRestart = false
  var sawRemoval = false
  for seed in BlockFuzz.seeds() {
    let evaluation = BlockFuzz.evaluate(seed)
    sawWire = sawWire || evaluation.edges.contains { $0.hasPrefix("wire:") }
    sawEnqueue = sawEnqueue || evaluation.edges.contains { $0.hasPrefix("script:enqueue:") }
    sawDispatch = sawDispatch || evaluation.edges.contains { $0.hasPrefix("script:dispatch:") }
    sawCompletion = sawCompletion || evaluation.edges.contains { $0.hasPrefix("script:complete:") }
    sawRestart = sawRestart || evaluation.edges.contains { $0.hasPrefix("script:restart:") }
    sawRemoval = sawRemoval || evaluation.edges.contains { $0.hasPrefix("script:remove:") }
  }
  #expect(sawWire)
  #expect(sawEnqueue)
  #expect(sawDispatch)
  #expect(sawCompletion)
  #expect(sawRestart)
  #expect(sawRemoval)
}

@Test func blockMutatedSeedsExposeNoDefects() {
  // Mutations cross wire canonicality, operation shapes, QoS bypass,
  // dependency order, replay epochs and removal order; none may make the
  // production scheduler disagree with the independent ordering scan.
  var random = FuzzRandom(seed: 0x626c_6f63_6b73_6368)
  var checked = 0
  for seed in BlockFuzz.seeds() {
    for mutation in FuzzMutation.allCases {
      var bytes = seed
      mutate(&bytes, mutation, other: seed, limit: BlockFuzz.maximumInputBytes, random: &random)
      let evaluation = BlockFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(mutation): \(evaluation.failures)"))
      checked += 1
    }
  }
  #expect(checked > 0)
}

@Test func blockArbitraryInputsExposeNoDefects() {
  var random = FuzzRandom(seed: 0x7363_6865_6475_6c65)
  for length in [0, 1, 2, 8, 64, 128, 257, 512, BlockFuzz.maximumInputBytes] {
    for _ in 0..<8 {
      var bytes = [UInt8]()
      bytes.reserveCapacity(length)
      for _ in 0..<length { bytes.append(UInt8(truncatingIfNeeded: random.next())) }
      let evaluation = BlockFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "len \(length): \(evaluation.failures)"))
    }
  }
}
