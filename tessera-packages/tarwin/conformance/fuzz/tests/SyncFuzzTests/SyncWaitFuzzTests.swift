import FuzzCore
import SyncFuzz
import Testing

@Test func syncWaitSeedsExposeNoDefects() {
  for seed in SyncWaitFuzz.seeds() {
    let evaluation = SyncWaitFuzz.evaluate(seed)
    #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(evaluation.failures)"))
  }
}

@Test func syncWaitSeedsReachHostileAndAcceptedPaths() {
  var sawArm = false
  var sawWake = false
  var sawRequeue = false
  var sawFinish = false
  var sawSleep = false
  var sawObjectArm = false
  var sawObjectWake = false
  var sawSnapshot = false
  for seed in SyncWaitFuzz.seeds() {
    let evaluation = SyncWaitFuzz.evaluate(seed)
    sawArm = sawArm || evaluation.edges.contains("op:arm")
    sawWake = sawWake || evaluation.edges.contains("op:wake")
    sawRequeue = sawRequeue || evaluation.edges.contains("op:requeue")
    sawFinish = sawFinish || evaluation.edges.contains("op:finish")
    sawSleep = sawSleep || evaluation.edges.contains("op:arm-sleep")
    sawObjectArm = sawObjectArm || evaluation.edges.contains("op:arm-object")
    sawObjectWake = sawObjectWake || evaluation.edges.contains("op:wake-object")
    sawSnapshot = sawSnapshot || evaluation.edges.contains("op:snapshot")
  }
  #expect(sawArm)
  #expect(sawWake)
  #expect(sawRequeue)
  #expect(sawFinish)
  #expect(sawSleep)
  #expect(sawObjectArm)
  #expect(sawObjectWake)
  #expect(sawSnapshot)
}

@Test func syncWaitMutatedSeedsExposeNoDefects() {
  // Deterministic mutation walk: every seed mutated by every mutation kind
  // must still satisfy every section 15.2 property, however hostile the
  // widths, alignments, tickets and requeue shapes become.
  var random = FuzzRandom(seed: 0x7379_6e63_7761_6974)
  var checked = 0
  for seed in SyncWaitFuzz.seeds() {
    for mutation in FuzzMutation.allCases {
      var bytes = seed
      mutate(&bytes, mutation, other: seed, limit: SyncWaitFuzz.maximumInputBytes, random: &random)
      let evaluation = SyncWaitFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(mutation): \(evaluation.failures)"))
      checked += 1
    }
  }
  #expect(checked > 0)
}

@Test func syncWaitArbitraryInputsExposeNoDefects() {
  // Arbitrary byte strings of every length up to the harness maximum are
  // normalized into boundary shapes; none may expose a defect.
  var random = FuzzRandom(seed: 0xdead_beef_cafe_f00d)
  for length in [0, 1, 2, 3, 7, 34, 100, 280, 954] {
    for _ in 0..<8 {
      var bytes = [UInt8]()
      bytes.reserveCapacity(length)
      for _ in 0..<length { bytes.append(UInt8(truncatingIfNeeded: random.next())) }
      let evaluation = SyncWaitFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "len \(length): \(evaluation.failures)"))
    }
  }
}
