import FuzzCore
import JournalFuzz
import Testing

@Test func journalSeedsExposeNoDefects() {
  for seed in JournalFuzz.seeds() {
    let evaluation = JournalFuzz.evaluate(seed)
    #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(evaluation.failures)"))
  }
}

@Test func journalSeedsReachEverySurface() {
  var sawAnchor = false
  var sawRecovery = false
  var sawCommitted = false
  var sawCommitter = false
  var sawReboot = false
  var sawMalformed = false
  var sawTorn = false
  for seed in JournalFuzz.seeds() {
    let evaluation = JournalFuzz.evaluate(seed)
    sawAnchor = sawAnchor || evaluation.edges.contains { $0.hasPrefix("anchor:") }
    sawRecovery = sawRecovery || evaluation.edges.contains { $0.hasPrefix("recovery:") }
    sawCommitted = sawCommitted || evaluation.edges.contains { $0.hasPrefix("committed:") }
    sawCommitter = sawCommitter || evaluation.edges.contains { $0.hasPrefix("committer:") }
    sawReboot = sawReboot || evaluation.edges.contains("committer:reboot-recover")
    sawMalformed = sawMalformed || evaluation.edges.contains("anchor:malformed")
      || evaluation.edges.contains("recovery:malformed")
    sawTorn = sawTorn || evaluation.edges.contains("anchor:torn")
  }
  #expect(sawAnchor)
  #expect(sawRecovery)
  #expect(sawCommitted)
  #expect(sawCommitter)
  #expect(sawReboot)
  #expect(sawMalformed)
  #expect(sawTorn)
}

@Test func journalMutatedSeedsExposeNoDefects() {
  // Mutations move through checksums, generation parities, high-water
  // relations, power-cut ordinals and operation order; no mutation may make
  // partial publication or backward committed storage visible.
  var random = FuzzRandom(seed: 0x7472_6673_6a6f_7572)
  var checked = 0
  for seed in JournalFuzz.seeds() {
    for mutation in FuzzMutation.allCases {
      var bytes = seed
      mutate(&bytes, mutation, other: seed, limit: JournalFuzz.maximumInputBytes, random: &random)
      let evaluation = JournalFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(mutation): \(evaluation.failures)"))
      checked += 1
    }
  }
  #expect(checked > 0)
}

@Test func journalArbitraryInputsExposeNoDefects() {
  var random = FuzzRandom(seed: 0x9645_2a31_cafe_beef)
  for length in [0, 1, 2, 3, 8, 32, 100, 300, JournalFuzz.maximumInputBytes] {
    for _ in 0..<8 {
      var bytes = [UInt8]()
      bytes.reserveCapacity(length)
      for _ in 0..<length { bytes.append(UInt8(truncatingIfNeeded: random.next())) }
      let evaluation = JournalFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "len \(length): \(evaluation.failures)"))
    }
  }
}
