import FuzzCore
import SyscallDispatchFuzz
import Testing

@Test func syscallDispatchSeedsExposeNoDefects() {
  for seed in SyscallDispatchFuzz.seeds() {
    let evaluation = SyscallDispatchFuzz.evaluate(seed)
    #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(evaluation.failures)"))
  }
}

@Test func syscallDispatchSeedsReachEverySurface() {
  var sawTailSuccess = false
  var sawTailRefusal = false
  var sawBadOrigin = false
  var sawExit = false
  var sawLegacy = false
  var sawNumbered = false
  for seed in SyscallDispatchFuzz.seeds() {
    let evaluation = SyscallDispatchFuzz.evaluate(seed)
    sawTailSuccess = sawTailSuccess || evaluation.edges.contains("copy:succeeded")
    sawTailRefusal = sawTailRefusal || evaluation.edges.contains("copy:failed")
    sawBadOrigin = sawBadOrigin || evaluation.edges.contains("origin:false")
    sawExit = sawExit || evaluation.edges.contains("outcome:stop")
    sawLegacy = sawLegacy || evaluation.edges.contains("provider:legacy")
    sawNumbered = sawNumbered || evaluation.edges.contains("provider:numbered")
  }
  #expect(sawTailSuccess)
  #expect(sawTailRefusal)
  #expect(sawBadOrigin)
  #expect(sawExit)
  #expect(sawLegacy)
  #expect(sawNumbered)
}

@Test func syscallDispatchMutatedSeedsExposeNoDefects() {
  var random = FuzzRandom(seed: 0x7379_7363_616c_6c64)
  var checked = 0
  for seed in SyscallDispatchFuzz.seeds() {
    for mutation in FuzzMutation.allCases {
      var bytes = seed
      mutate(&bytes, mutation, other: seed, limit: SyscallDispatchFuzz.maximumInputBytes, random: &random)
      let evaluation = SyscallDispatchFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "\(mutation): \(evaluation.failures)"))
      checked += 1
    }
  }
  #expect(checked > 0)
}

@Test func syscallDispatchArbitraryInputsExposeNoDefects() {
  var random = FuzzRandom(seed: 0x64f3_57a1_9c2e_4001)
  for length in [0, 1, 2, 7, 10, 26, 60, SyscallDispatchFuzz.maximumInputBytes] {
    for _ in 0..<8 {
      var bytes = [UInt8]()
      bytes.reserveCapacity(length)
      for _ in 0..<length { bytes.append(UInt8(truncatingIfNeeded: random.next())) }
      let evaluation = SyscallDispatchFuzz.evaluate(bytes)
      #expect(evaluation.failures.isEmpty, Comment(rawValue: "len \(length): \(evaluation.failures)"))
    }
  }
}
