import Foundation
import KCore
import Testing

private func allocateAtomicBitsetWords(
  bitCount: Int
) -> (storage: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<KernelAtomicUInt64>)? {
  let byteCount = KernelAtomicBitset.wordCount(forBitCount: bitCount) * MemoryLayout<UInt64>.size
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: byteCount, alignment: MemoryLayout<UInt64>.alignment)
  guard let words = KernelAtomicBitset.initializeWords(storage, bitCount: bitCount) else {
    storage.deallocate()
    return nil
  }
  return (storage, words)
}

@Test func atomicBitsetStorageFormationValidatesShapeAndCapacity() {
  let bitCount = 130
  #expect(KernelAtomicBitset.wordCount(forBitCount: bitCount) == 3)
  #expect(KernelAtomicBitset.wordCount(forBitCount: 0) == 0)

  let tooSmall = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  #expect(KernelAtomicBitset.initializeWords(tooSmall, bitCount: bitCount) == nil)
  tooSmall.deallocate()

  let unalignedStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
  if let base = unalignedStorage.baseAddress {
    let unaligned = UnsafeMutableRawBufferPointer(
      start: base.advanced(by: 1), count: 24)
    #expect(KernelAtomicBitset.initializeWords(unaligned, bitCount: bitCount) == nil)
  }
  unalignedStorage.deallocate()

  guard let allocation = allocateAtomicBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic bitset storage was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }
  guard let bits = KernelAtomicBitset(words: allocation.words, bitCount: bitCount) else {
    Issue.record("atomic bitset view was not initialized")
    return
  }
  var invalidFormsRefused = true
  if let _ = KernelAtomicBitset(words: allocation.words, bitCount: 0) { invalidFormsRefused = false }
  if let _ = KernelAtomicBitset(words: allocation.words, bitCount: 193) { invalidFormsRefused = false }
  #expect(bits.capacity == bitCount && invalidFormsRefused)
}

@Test func atomicBitsetMutationsAndScansObserveExactBitBoundaries() {
  guard let allocation = allocateAtomicBitsetWords(bitCount: 130),
    let bits = KernelAtomicBitset(words: allocation.words, bitCount: 130)
  else {
    Issue.record("atomic bitset was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }

  var correct = true
  correct = correct && bits.testAndSetRelease(0) == false
  correct = correct && bits.testAndSetRelaxed(0) == true
  correct = correct && bits.testAndSetAcquire(63) == false
  correct = correct && bits.testAndSetAcqRel(64) == false
  correct = correct && bits.testAndSetSeqCst(129) == false
  correct = correct && bits.testAndSetRelaxed(130) == nil
  correct = correct && bits.testAndSetRelaxed(-1) == nil
  correct = correct && bits.containsAcquire(0)
  correct = correct && bits.containsRelaxed(63)
  correct = correct && bits.containsSeqCst(64)
  correct = correct && bits.containsAcquire(129)
  correct = correct && !bits.containsAcquire(1)
  correct = correct && !bits.containsAcquire(130)
  correct = correct && bits.firstSetAcquire() == 0
  correct = correct && bits.firstClearAcquire() == 1

  correct = correct && bits.testAndClearRelaxed(0) == true
  correct = correct && bits.testAndClearRelaxed(0) == false
  correct = correct && bits.testAndClearAcquire(63) == true
  correct = correct && bits.testAndClearRelease(64) == true
  correct = correct && bits.testAndClearAcqRel(129) == true
  correct = correct && bits.testAndClearSeqCst(129) == false
  correct = correct && bits.testAndClearRelaxed(130) == nil
  correct = correct && bits.firstSetAcquire() == nil
  correct = correct && bits.firstClearAcquire() == 0
  #expect(correct)
}

@Test func atomicBitsetClaimFirstClearClaimsEveryBitExactlyOnceSequentially() {
  let bitCount = 97
  guard let allocation = allocateAtomicBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicBitset(words: allocation.words, bitCount: bitCount)
  else {
    Issue.record("atomic bitset was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }

  var exact = true
  for expected in 0..<bitCount {
    exact = exact && bits.claimFirstClear() == expected
  }
  exact = exact && bits.claimFirstClear() == nil
  exact = exact && bits.firstClearAcquire() == nil
  exact = exact && bits.firstSetAcquire() == 0
  #expect(exact)
}

@Test func atomicBitsetSequentialChurnMatchesAReferenceBitmap() {
  let bitCount = 173
  guard let allocation = allocateAtomicBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicBitset(words: allocation.words, bitCount: bitCount)
  else {
    Issue.record("atomic bitset was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }

  var model = [Bool](repeating: false, count: bitCount)
  var exact = true
  for step in 0..<1_500 {
    let bit = (step * 73 + step / 3) % bitCount
    if step % 5 == 4 {
      let wasSet = bits.testAndClearAcqRel(bit)
      exact = exact && wasSet == model[bit]
      model[bit] = false
    } else {
      let wasSet = bits.testAndSetAcqRel(bit)
      exact = exact && wasSet == model[bit]
      model[bit] = true
    }
    let sample = (step * 31 + 7) % bitCount
    exact = exact && bits.containsAcquire(sample) == model[sample]
  }

  var firstModelSet: Int?
  var firstModelClear: Int?
  for bit in 0..<bitCount {
    if model[bit], firstModelSet == nil { firstModelSet = bit }
    if !model[bit], firstModelClear == nil { firstModelClear = bit }
  }
  exact = exact && bits.firstSetAcquire() == firstModelSet
  exact = exact && bits.firstClearAcquire() == firstModelClear
  #expect(exact)
}

@Test func atomicBitsetClaimsContiguousRunsAcrossWordBoundaries() {
  let bitCount = 130
  guard let allocation = allocateAtomicBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic bitset storage was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }
  guard let bits = KernelAtomicBitset(words: allocation.words, bitCount: bitCount) else {
    Issue.record("atomic bitset was not initialized")
    return
  }

  let first = bits.claimFirstClearRun(length: 1)
  let triple = bits.claimFirstClearRun(length: 3)
  let crossing = bits.claimFirstClearRun(length: 64)
  let impossible = bits.claimFirstClearRun(length: 64)
  var exact = first == 0 && triple == 1 && crossing == 4 && impossible == nil
  for bit in 0..<bitCount {
    let expected = bit == 0 || (bit >= 1 && bit < 4) || (bit >= 4 && bit < 68)
    exact = exact && bits.containsAcquire(bit) == expected
  }

  exact = exact && bits.clearRunRelease(start: 10, length: 10)
  exact = exact && bits.claimFirstClearRun(length: 10) == 10
  exact = exact && bits.claimFirstClearRun(length: 0) == nil
  exact = exact && bits.claimFirstClearRun(length: bitCount + 1) == nil
  exact = exact && !bits.clearRunRelease(start: bitCount - 2, length: 3)
  exact = exact && bits.clearRunRelease(start: 0, length: 68)
  exact = exact && bits.claimFirstClearRun(length: 64) == 0
  #expect(exact)
}

@Test func atomicBitsetRunChurnMatchesAReferenceBitmap() {
  let bitCount = 311
  guard let allocation = allocateAtomicBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic bitset storage was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }
  guard let bits = KernelAtomicBitset(words: allocation.words, bitCount: bitCount) else {
    Issue.record("atomic bitset was not initialized")
    return
  }

  var model = [Bool](repeating: false, count: bitCount)
  var owned: [(start: Int, length: Int)] = []
  var exact = true
  for step in 0..<1_200 {
    if step % 3 == 2, !owned.isEmpty {
      let run = owned.removeFirst()
      exact = exact && bits.clearRunRelease(start: run.start, length: run.length)
      for bit in run.start..<(run.start + run.length) { model[bit] = false }
    } else {
      let length = step % 17 + 1
      var candidate: Int?
      var consecutive = 0
      var start = 0
      for bit in 0..<bitCount {
        if !model[bit] {
          if consecutive == 0 { start = bit }
          consecutive += 1
          if consecutive == length { candidate = start; break }
        } else {
          consecutive = 0
        }
      }
      let claimed = bits.claimFirstClearRun(length: length)
      exact = exact && claimed == candidate
      if let claimed {
        for bit in claimed..<(claimed + length) { model[bit] = true }
        owned.append((claimed, length))
      }
    }
    if step % 97 == 0 {
      let sample = (step * 41 + 3) % bitCount
      exact = exact && bits.containsAcquire(sample) == model[sample]
    }
  }
  for bit in 0..<bitCount { exact = exact && bits.containsAcquire(bit) == model[bit] }
  #expect(exact)
}

@Test func atomicBitsetContiguousRunClaimsNeverOverlapAcrossProcessors() {
  let bitCount = 1024
  let length = 3
  let threadCount = 4
  let perThreadCapacity = bitCount / length + 1
  guard let allocation = allocateAtomicBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic bitset storage was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }

  let results = UnsafeMutablePointer<Int>.allocate(capacity: threadCount * perThreadCapacity)
  let counts = UnsafeMutablePointer<Int>.allocate(capacity: threadCount)
  results.initialize(repeating: -1, count: threadCount * perThreadCapacity)
  counts.initialize(repeating: 0, count: threadCount)
  defer {
    results.deallocate()
    counts.deallocate()
  }
  nonisolated(unsafe) let words = allocation.words
  nonisolated(unsafe) let resultStorage = results
  nonisolated(unsafe) let countStorage = counts
  let group = DispatchGroup()

  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      guard let bits = KernelAtomicBitset(words: words, bitCount: bitCount) else {
        countStorage[thread] = -1
        group.leave()
        return
      }
      var count = 0
      while let start = bits.claimFirstClearRun(length: length), count < perThreadCapacity {
        resultStorage[thread * perThreadCapacity + count] = start
        count += 1
      }
      countStorage[thread] = count
      group.leave()
    }
  }
  group.wait()

  guard let bits = KernelAtomicBitset(words: allocation.words, bitCount: bitCount) else {
    Issue.record("atomic bitset was not initialized")
    return
  }
  var claims = [Int](repeating: 0, count: bitCount)
  var valid = true
  for thread in 0..<threadCount {
    valid = valid && counts[thread] >= 0
    for index in 0..<max(0, counts[thread]) {
      let start = results[thread * perThreadCapacity + index]
      valid = valid && start >= 0 && start + length <= bitCount
      if start >= 0 && start + length <= bitCount {
        for bit in start..<(start + length) { claims[bit] += 1 }
      }
    }
  }
  var exact = valid
  for bit in 0..<bitCount {
    exact = exact && claims[bit] <= 1
    exact = exact && bits.containsAcquire(bit) == (claims[bit] == 1)
  }
  #expect(exact)
}

@Test func atomicBitsetClaimsAreUniqueAcrossContendingProcessors() {
  let bitCount = 257
  let threadCount = 4
  guard let allocation = allocateAtomicBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic bitset storage was not initialized")
    return
  }
  defer {
    KernelAtomicBitset.deinitializeWords(allocation.words)
    allocation.storage.deallocate()
  }

  let claimCounts = UnsafeMutablePointer<Int>.allocate(capacity: threadCount)
  claimCounts.initialize(repeating: 0, count: threadCount)
  defer { claimCounts.deallocate() }
  nonisolated(unsafe) let words = allocation.words
  nonisolated(unsafe) let counts = claimCounts
  let group = DispatchGroup()

  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      guard let bits = KernelAtomicBitset(words: words, bitCount: bitCount) else {
        counts[thread] = -1
        group.leave()
        return
      }
      var claimed = 0
      while bits.claimFirstClear() != nil { claimed += 1 }
      counts[thread] = claimed
      group.leave()
    }
  }
  group.wait()

  var total = 0
  for thread in 0..<threadCount { total += claimCounts[thread] }
  // If two processors could receive the same clear-to-set transition, the
  // successful-claim total would exceed the fixed bitmap capacity. If a claim
  // were lost, a clear bit would remain and the claimants would not all have
  // observed exhaustion. One fast thread may legitimately win every race, so
  // distribution between threads is scheduling, not correctness evidence.
  #expect(total == bitCount)
}
