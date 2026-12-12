import Foundation
import KCore
import Testing

private func allocateAtomicSummaryBitsetWords(
  bitCount: Int
) -> (
  leafStorage: UnsafeMutableRawBufferPointer,
  leafWords: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
  summaryStorage: UnsafeMutableRawBufferPointer,
  summaryWords: UnsafeMutableBufferPointer<KernelAtomicUInt64>
)? {
  let leafCount = KernelAtomicSummaryBitset.wordCount(forBitCount: bitCount)
  let leafStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: leafCount * MemoryLayout<UInt64>.size,
    alignment: MemoryLayout<UInt64>.alignment)
  guard let leafWords = KernelAtomicSummaryBitset.initializeWords(
    leafStorage, bitCount: bitCount)
  else {
    leafStorage.deallocate()
    return nil
  }

  let summaryCount = KernelAtomicSummaryBitset.summaryWordCount(
    forLeafWordCount: leafCount)
  let summaryStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: summaryCount * MemoryLayout<UInt64>.size,
    alignment: MemoryLayout<UInt64>.alignment)
  guard let summaryWords = KernelAtomicSummaryBitset.initializeSummaryWords(
    summaryStorage, bitCount: bitCount)
  else {
    KernelAtomicSummaryBitset.deinitializeWords(leafWords)
    leafStorage.deallocate()
    summaryStorage.deallocate()
    return nil
  }
  return (leafStorage, leafWords, summaryStorage, summaryWords)
}

private func deallocateAtomicSummaryBitsetWords(
  _ allocation: (
    leafStorage: UnsafeMutableRawBufferPointer,
    leafWords: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    summaryStorage: UnsafeMutableRawBufferPointer,
    summaryWords: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  )
) {
  KernelAtomicSummaryBitset.deinitializeWords(allocation.leafWords)
  KernelAtomicSummaryBitset.deinitializeSummaryWords(allocation.summaryWords)
  allocation.leafStorage.deallocate()
  allocation.summaryStorage.deallocate()
}

/// Independent quadratic reference for lowest-aligned contiguous first fit.
/// It is intentionally simple: every aligned start is tested in index order
/// and every bit of the candidate extent is compared with the authoritative
/// model. The churn tests keep their dimensions small so this exhaustive
/// reference remains cheap.
private func referenceFirstClearRun(
  model: [Bool], length: Int, alignment: Int
) -> Int? {
  guard length > 0, length <= model.count, alignment > 0,
    alignment & (alignment - 1) == 0
  else { return nil }
  var start = 0
  while start <= model.count - length {
    if start % alignment == 0 {
      var clear = true
      for bit in start..<(start + length) where model[bit] {
        clear = false
        break
      }
      if clear { return start }
    }
    start += 1
  }
  return nil
}

@Test func atomicSummaryBitsetStorageFormationValidatesShapeAndCapacity() {
  let bitCount = 300_000
  let leafCount = KernelAtomicSummaryBitset.wordCount(forBitCount: bitCount)
  let summaryCount = KernelAtomicSummaryBitset.summaryWordCount(forLeafWordCount: leafCount)
  #expect(leafCount == (bitCount + 63) / 64)
  #expect(summaryCount > 2)

  let tooSmall = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  #expect(KernelAtomicSummaryBitset.initializeWords(tooSmall, bitCount: bitCount) == nil)
  #expect(
    KernelAtomicSummaryBitset.initializeSummaryWords(tooSmall, bitCount: bitCount) == nil)
  tooSmall.deallocate()

  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }
  guard let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset view was not initialized")
    return
  }
  var invalidFormsRefused = true
  if let _ = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: 0)
  {
    invalidFormsRefused = false
  }
  if let _ = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords,
    bitCount: bitCount + 64)
  {
    invalidFormsRefused = false
  }
  #expect(bits.capacity == bitCount && invalidFormsRefused)
}

@Test func atomicSummaryBitsetOrderingSurfacePreservesBitSemantics() {
  let bitCount = 1_300
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var exact = true
  exact = exact && bits.testAndSetRelaxed(0) == false
  exact = exact && bits.testAndSetAcquire(1) == false
  exact = exact && bits.testAndSetRelease(64) == false
  exact = exact && bits.testAndSetAcqRel(65) == false
  exact = exact && bits.testAndSetSeqCst(129) == false
  exact = exact && bits.containsRelaxed(0)
  exact = exact && bits.containsAcquire(64)
  exact = exact && bits.containsSeqCst(129)
  exact = exact && bits.firstSetRelaxed() == 0
  exact = exact && bits.firstSetAcquire() == 0
  exact = exact && bits.firstSetSeqCst() == 0
  exact = exact && bits.firstClearRelaxed() == 2
  exact = exact && bits.firstClearAcquire() == 2
  exact = exact && bits.firstClearSeqCst() == 2

  exact = exact && bits.testAndClearRelaxed(0) == true
  exact = exact && bits.testAndClearAcquire(1) == true
  exact = exact && bits.testAndClearRelease(64) == true
  exact = exact && bits.testAndClearAcqRel(65) == true
  exact = exact && bits.testAndClearSeqCst(129) == true
  exact = exact && bits.firstSetRelaxed() == nil
  exact = exact && bits.firstClearAcquire() == 0
  #expect(exact)
}

@Test func atomicSummaryBitsetSelectsExactlyAcrossMultipleTreeLevels() {
  let bitCount = 300_000
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var exact = bits.firstSetSeqCst() == nil
  exact = exact && bits.firstClearSeqCst() == 0

  let highBit = bitCount - 1
  exact = exact && bits.testAndSetSeqCst(highBit) == false
  exact = exact && bits.firstSetSeqCst() == highBit
  exact = exact && bits.firstClearSeqCst() == 0
  exact = exact && bits.testAndSetSeqCst(4096) == false
  exact = exact && bits.firstSetSeqCst() == 4096

  // Fill the first leaf word. Its clear-present lane must become empty even
  // though neighbouring leaf words keep the rest of the tree nonempty.
  for bit in 0..<64 {
    exact = exact && bits.testAndSetSeqCst(bit) == false
  }
  exact = exact && bits.firstClearSeqCst() == 64
  exact = exact && bits.testAndClearSeqCst(5) == true
  exact = exact && bits.firstClearSeqCst() == 5
  exact = exact && bits.testAndClearSeqCst(highBit) == true
  exact = exact && bits.firstSetSeqCst() == 0
  exact = exact && bits.testAndSetSeqCst(bitCount) == nil
  exact = exact && bits.testAndClearSeqCst(-1) == nil
  #expect(exact)
}

@Test func atomicSummaryBitsetRebuildsSummaryFromPinnedLeafState() {
  let bitCount = 9_000
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  guard let leafBase = allocation.leafWords.baseAddress else {
    Issue.record("atomic summary bitset leaf storage had no base")
    return
  }
  _ = leafBase.pointee.bitwiseOrSeqCst(UInt64(1) << 3)
  let highWord = (bitCount - 1) / 64
  _ = leafBase.advanced(by: highWord).pointee.bitwiseOrSeqCst(
    UInt64(1) << UInt64((bitCount - 1) & 63))

  guard let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset view was not initialized")
    return
  }
  // Before the explicit initialization-time rebuild the validator must not
  // mistake the seeded leaf state for a correct summary merely because the
  // leaves themselves are readable.
  let validBeforeRebuild = bits.validate()
  #expect(!validBeforeRebuild)
  bits.rebuildSummaryDuringInitialization()
  let validAfterRebuild = bits.validate()
  #expect(validAfterRebuild)
  #expect(bits.firstSetSeqCst() == 3)
  #expect(bits.firstClearSeqCst() == 0)
  #expect(bits.countSetSeqCst() == 2)
  #expect(bits.countClearSeqCst() == bitCount - 2)
  #expect(bits.rankSetSeqCst(before: 4) == 1)
  #expect(bits.rankSetSeqCst(before: bitCount - 1) == 1)
  #expect(bits.selectSetSeqCst(0) == 3)
  #expect(bits.selectSetSeqCst(1) == bitCount - 1)
}

@Test func atomicSummaryBitsetSequentialChurnMatchesAReferenceBitmap() {
  let bitCount = 70_000
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var model = [Bool](repeating: false, count: bitCount)
  var exact = true
  for step in 0..<1_500 {
    let bit = (step * 4_097 + step / 7) % bitCount
    if step % 5 == 4 {
      exact = exact && bits.testAndClearSeqCst(bit) == model[bit]
      model[bit] = false
    } else {
      exact = exact && bits.testAndSetSeqCst(bit) == model[bit]
      model[bit] = true
    }
    if step % 97 == 0 {
      let sample = (step * 211 + 17) % bitCount
      exact = exact && bits.containsSeqCst(sample) == model[sample]
    }
  }

  var firstModelSet: Int?
  var firstModelClear: Int?
  for bit in 0..<bitCount {
    if model[bit], firstModelSet == nil { firstModelSet = bit }
    if !model[bit], firstModelClear == nil { firstModelClear = bit }
  }
  exact = exact && bits.firstSetSeqCst() == firstModelSet
  exact = exact && bits.firstClearSeqCst() == firstModelClear
  exact = exact && bits.validate()
  #expect(exact)
}

@Test func atomicSummaryBitsetExactRunClaimsRepairIndexesAcrossWordBoundaries() {
  let bitCount = 10_000
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var exact = !bits.claimRun(start: -1, length: 1)
  exact = exact && !bits.claimRun(start: 0, length: 0)
  exact = exact && !bits.claimRun(start: bitCount - 1, length: 2)
  exact = exact && !bits.clearRunRelease(start: bitCount, length: 1)

  // Bits 61..190 cross three leaf words. The middle word is entirely inside
  // the extent, exercising the full-word mask form.
  exact = exact && bits.claimRun(start: 61, length: 130)
  for bit in 0..<192 {
    let expected = bit >= 61 && bit < 191
    exact = exact && bits.containsSeqCst(bit) == expected
  }
  exact = exact && bits.validate()
  exact = exact && bits.firstSetSeqCst() == 61
  exact = exact && bits.firstClearSeqCst() == 0

  // An overlapping exact reservation fails without disturbing the successful
  // claim or either selection tree.
  exact = exact && !bits.claimRun(start: 60, length: 2)
  exact = exact && !bits.claimRun(start: 190, length: 20)
  exact = exact && bits.validate()
  exact = exact && bits.containsSeqCst(61) && bits.containsSeqCst(190)

  // The final partial leaf word is part of the exact extent domain; bits
  // above bitCount remain nonexistent rather than becoming ownership.
  exact = exact && bits.claimRun(start: bitCount - 67, length: 67)
  exact = exact && bits.validate()
  exact = exact && bits.containsSeqCst(bitCount - 1)
  exact = exact && !bits.claimRun(start: bitCount - 1, length: 1)

  exact = exact && bits.clearRunRelease(start: 61, length: 130)
  for bit in 55..<196 {
    let expected = bit >= bitCount - 67
    exact = exact && bits.containsSeqCst(bit) == expected
  }
  exact = exact && bits.validate()
  exact = exact && bits.firstClearSeqCst() == 0

  // A one-word exact claim can fill a leaf completely, making its clear lane
  // empty; releasing it repairs the same transition in reverse.
  exact = exact && bits.claimRun(start: 0, length: 64)
  exact = exact && bits.firstClearSeqCst() == 64
  exact = exact && bits.validate()
  exact = exact && bits.clearRunRelease(start: 0, length: 64)
  exact = exact && bits.firstClearSeqCst() == 0
  exact = exact && bits.validate()
  #expect(exact)
}

@Test func atomicSummaryBitsetFailedExactRunRollsBackEveryPartialWord() {
  let bitCount = 2_048
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  // Bit 80 is foreign ownership in the second word. The failed claim first
  // wins bits 30...63 in word zero and must roll them back without clearing
  // the foreign bit or poisoning either summary tree.
  let blockingBitWasAlreadySet = bits.testAndSetSeqCst(80)
  #expect(blockingBitWasAlreadySet == false)
  let blockedClaim = bits.claimRun(start: 30, length: 100)
  #expect(!blockedClaim)
  var exact = true
  for bit in 0..<130 {
    exact = exact && bits.containsSeqCst(bit) == (bit == 80)
  }
  exact = exact && bits.validate()
  exact = exact && bits.firstSetSeqCst() == 80
  exact = exact && bits.firstClearSeqCst() == 0

  // Once the foreign owner releases the blocking bit, the same extent can be
  // claimed exactly. This proves rollback left no ownership behind.
  exact = exact && bits.testAndClearSeqCst(80) == true
  exact = exact && bits.claimRun(start: 30, length: 100)
  for bit in 0..<130 {
    exact = exact && bits.containsSeqCst(bit) == (bit >= 30 && bit < 130)
  }
  exact = exact && bits.validate()
  #expect(exact)
}

@Test func atomicSummaryBitsetExactRunChurnMatchesAReferenceBitmap() {
  let bitCount = 4_096
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var model = [Bool](repeating: false, count: bitCount)
  var activeRuns: [(start: Int, length: Int)] = []
  var exact = true
  for step in 0..<320 {
    let length = 1 + (step * 37 + step / 5) % 129
    let start = (step * 691 + step / 3) % (bitCount - length + 1)
    var available = true
    for bit in start..<(start + length) where model[bit] {
      available = false
      break
    }
    let claimed = bits.claimRun(start: start, length: length)
    exact = exact && claimed == available
    if claimed {
      for bit in start..<(start + length) { model[bit] = true }
      activeRuns.append((start, length))
    } else {
      // A refused claim is failure-atomic: every bit, inside and outside the
      // overlap that caused refusal, still matches the authoritative model.
      for bit in start..<(start + length) {
        exact = exact && bits.containsSeqCst(bit) == model[bit]
      }
    }

    if step % 7 == 6, !activeRuns.isEmpty {
      let oldest = activeRuns.removeFirst()
      exact = exact && bits.clearRunRelease(start: oldest.start, length: oldest.length)
      for bit in oldest.start..<(oldest.start + oldest.length) { model[bit] = false }
    }
    if step % 31 == 0 {
      let sample = (step * 211 + 17) % bitCount
      exact = exact && bits.containsSeqCst(sample) == model[sample]
    }
  }

  for run in activeRuns {
    exact = exact && bits.clearRunRelease(start: run.start, length: run.length)
    for bit in run.start..<(run.start + run.length) { model[bit] = false }
  }
  exact = exact && bits.validate()
  exact = exact && bits.firstSetSeqCst() == nil
  exact = exact && bits.firstClearSeqCst() == 0
  #expect(exact)
}

@Test func atomicSummaryBitsetFirstFitRunsChooseLowestAlignedExtentAcrossBoundaries() {
  let bitCount = 150
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  let zeroLengthClaim = bits.claimFirstClearRun(length: 0)
  let oversizedClaim = bits.claimFirstClearRun(length: bitCount + 1)
  let zeroAlignmentClaim = bits.claimFirstClearRun(length: 1, alignment: 0)
  let negativeAlignmentClaim = bits.claimFirstClearRun(length: 1, alignment: -4)
  let nonPowerAlignmentClaim = bits.claimFirstClearRun(length: 1, alignment: 3)
  #expect(zeroLengthClaim == nil)
  #expect(oversizedClaim == nil)
  #expect(zeroAlignmentClaim == nil)
  #expect(negativeAlignmentClaim == nil)
  #expect(nonPowerAlignmentClaim == nil)

  // Occupy bits 0...60. The first clear run therefore begins at 61, crosses
  // leaf-word boundaries at 63/64 and 127/128, and ends in the partial final
  // leaf. A length-60 four-bit-aligned extent cannot start at 61 or 62; 64 is
  // the lowest aligned start that fits.
  let lowReservation = bits.claimRun(start: 0, length: 61)
  #expect(lowReservation)
  let crossingAlignedClaim = bits.claimFirstClearRun(length: 60, alignment: 4)
  #expect(crossingAlignedClaim == 64)
  var crossingBitsExact = true
  for bit in 64..<124 {
    crossingBitsExact = bits.containsSeqCst(bit) && crossingBitsExact
  }
  #expect(crossingBitsExact)

  // The holes before the aligned extent are still available to unaligned
  // first-fit allocation, in lowest-first order.
  let firstHoleClaim = bits.claimFirstClearRun(length: 1)
  let secondHoleClaim = bits.claimFirstClearRun(length: 1)
  #expect(firstHoleClaim == 61)
  #expect(secondHoleClaim == 62)

  // Bits 124...149 form the only remaining multiword run. Its first
  // eight-bit-aligned start is 128, and the exact extent ends before the
  // bitmap's partial final leaf padding.
  let finalAlignedClaim = bits.claimFirstClearRun(length: 20, alignment: 8)
  let absentRunClaim = bits.claimFirstClearRun(length: 5)
  #expect(finalAlignedClaim == 128)
  #expect(absentRunClaim == nil)

  var exact = true
  for bit in 0..<bitCount {
    let expected = bit <= 62 || (bit >= 64 && bit < 124) || (bit >= 128 && bit < 148)
    exact = exact && bits.containsSeqCst(bit) == expected
  }
  exact = exact && bits.validate()
  exact = exact && bits.countSetSeqCst() == 143
  exact = exact && bits.countClearSeqCst() == 7
  #expect(exact)
}

@Test func atomicSummaryBitsetFirstFitRunChurnMatchesAReferenceBitmap() {
  let bitCount = 1_536
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var model = [Bool](repeating: false, count: bitCount)
  var activeRuns: [(start: Int, length: Int)] = []
  let alignments = [1, 2, 4, 8, 16, 64]
  var exact = true

  // Seed external exact reservations so first fit must skip holes, aligned
  // and unaligned occupied fragments, and several leaf-group boundaries.
  let seeded = [(start: 3, length: 19), (start: 61, length: 130), (start: 511, length: 33)]
  for reservation in seeded {
    exact = exact && bits.claimRun(start: reservation.start, length: reservation.length)
    for bit in reservation.start..<(reservation.start + reservation.length) {
      model[bit] = true
    }
  }

  for step in 0..<180 {
    let length = 1 + (step * 29 + step / 4) % 97
    let alignment = alignments[(step * 5 + step / 3) % alignments.count]
    let expected = referenceFirstClearRun(model: model, length: length, alignment: alignment)
    let actual = bits.claimFirstClearRun(length: length, alignment: alignment)
    exact = exact && actual == expected
    if let start = actual {
      for bit in start..<(start + length) { model[bit] = true }
      activeRuns.append((start, length))
    }

    if step % 5 == 4, !activeRuns.isEmpty {
      let oldest = activeRuns.removeFirst()
      exact = exact && bits.clearRunRelease(start: oldest.start, length: oldest.length)
      for bit in oldest.start..<(oldest.start + oldest.length) { model[bit] = false }
    }
    if step % 23 == 0 {
      let sample = (step * 41 + 7) % bitCount
      exact = exact && bits.containsSeqCst(sample) == model[sample]
      exact = exact && bits.validate()
    }
  }

  // A nil answer is failure-atomic in the model: every bit remains exactly as
  // the reference describes. Then releasing all live first-fit extents leaves
  // only the externally seeded reservations.
  _ = bits.claimFirstClearRun(length: bitCount, alignment: 1)
  for bit in 0..<bitCount {
    exact = exact && bits.containsSeqCst(bit) == model[bit]
  }
  for run in activeRuns {
    exact = exact && bits.clearRunRelease(start: run.start, length: run.length)
    for bit in run.start..<(run.start + run.length) { model[bit] = false }
  }
  exact = exact && bits.validate()
  #expect(exact)
}

@Test func atomicSummaryBitsetFirstFitRunsExhaustExactlyAcrossContendingProcessors() {
  let runLength = 64
  let runCount = 128
  let bitCount = runLength * runCount
  let threadCount = 4
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  let claimCounts = UnsafeMutablePointer<Int>.allocate(capacity: threadCount)
  claimCounts.initialize(repeating: 0, count: threadCount)
  defer { claimCounts.deallocate() }
  nonisolated(unsafe) let leafWords = allocation.leafWords
  nonisolated(unsafe) let summaryWords = allocation.summaryWords
  nonisolated(unsafe) let counts = claimCounts
  let group = DispatchGroup()

  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      defer { group.leave() }
      guard let bits = KernelAtomicSummaryBitset(
        words: leafWords, summary: summaryWords, bitCount: bitCount)
      else {
        counts[thread] = -1
        return
      }
      var claimed = 0
      while bits.claimFirstClearRun(length: runLength, alignment: runLength) != nil {
        claimed += 1
      }
      counts[thread] = claimed
    }
  }
  group.wait()

  var total = 0
  for thread in 0..<threadCount { total += claimCounts[thread] }
  var quiescentExact = false
  if let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  {
    quiescentExact = bits.firstClearSeqCst() == nil && bits.validate()
  }
  // The aligned length-64 extents exactly tile the bitmap. If a clear-to-set
  // transition is duplicated or lost the serialized leaf ownership cannot
  // yield exactly one full tiling; summary validation must agree after every
  // claimant's rollback and repair path has returned.
  #expect(total == runCount && quiescentExact)
}

@Test func atomicSummaryBitsetExactRunClaimAdmitsOneOwnerAcrossContendingProcessors() {
  let bitCount = 4_096
  let threadCount = 8
  let rounds = 80
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  let contestedSuccesses = UnsafeMutablePointer<Int>.allocate(capacity: threadCount)
  let privateFailures = UnsafeMutablePointer<Int>.allocate(capacity: threadCount)
  contestedSuccesses.initialize(repeating: 0, count: threadCount)
  privateFailures.initialize(repeating: 0, count: threadCount)
  defer {
    contestedSuccesses.deallocate()
    privateFailures.deallocate()
  }
  nonisolated(unsafe) let leafWords = allocation.leafWords
  nonisolated(unsafe) let summaryWords = allocation.summaryWords
  nonisolated(unsafe) let successes = contestedSuccesses
  nonisolated(unsafe) let failures = privateFailures
  let group = DispatchGroup()

  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      defer { group.leave() }
      guard let bits = KernelAtomicSummaryBitset(
        words: leafWords, summary: summaryWords, bitCount: bitCount)
      else {
        failures[thread] = -1
        return
      }
      var won = 0
      var failed = 0
      for round in 0..<rounds {
        // Every processor contends for one cross-word extent. At most one
        // compare-exchange owner can ever receive it.
        if bits.claimRun(start: 731, length: 141) { won += 1 }

        // Concurrent disjoint claims and releases force the failed contested
        // claims to roll back while unrelated parts of the same leaf words
        // are changing. The ranges are separated by thread and never overlap.
        let privateStart = 2_048 + thread * 128 + (round & 1)
        if !bits.claimRun(start: privateStart, length: 67)
          || !bits.clearRunRelease(start: privateStart, length: 67)
        {
          failed += 1
        }
      }
      successes[thread] = won
      failures[thread] = failed
    }
  }
  group.wait()

  var totalWins = 0
  var totalPrivateFailures = 0
  for thread in 0..<threadCount {
    totalWins += contestedSuccesses[thread]
    totalPrivateFailures += privateFailures[thread]
  }

  var quiescentExact = false
  var contestedStateExact = false
  if let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  {
    contestedStateExact = true
    for bit in 731..<872 {
      contestedStateExact = contestedStateExact && bits.containsSeqCst(bit)
    }
    for thread in 0..<threadCount {
      for round in 0..<2 {
        let privateStart = 2_048 + thread * 128 + round
        for bit in privateStart..<(privateStart + 67) {
          contestedStateExact = contestedStateExact && !bits.containsSeqCst(bit)
        }
      }
    }
    quiescentExact = bits.validate()
  }
  #expect(totalWins == 1)
  #expect(totalPrivateFailures == 0)
  #expect(contestedStateExact && quiescentExact)
}

@Test func atomicSummaryBitsetConcurrentChurnLeavesExactQuiescentTrees() {
  let bitCount = 4_096
  let threadCount = 4
  let iterations = 400
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  nonisolated(unsafe) let leafWords = allocation.leafWords
  nonisolated(unsafe) let summaryWords = allocation.summaryWords
  let group = DispatchGroup()
  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      defer { group.leave() }
      guard let bits = KernelAtomicSummaryBitset(
        words: leafWords, summary: summaryWords, bitCount: bitCount)
      else { return }
      for step in 0..<iterations {
        let bit = (step * 17 + thread * 5) % bitCount
        if ((step + thread) & 1) == 0 {
          if thread < 2 { _ = bits.testAndSetAcqRel(bit) } else { _ = bits.testAndSetSeqCst(bit) }
        } else {
          if thread < 2 { _ = bits.testAndClearAcqRel(bit) } else { _ = bits.testAndClearSeqCst(bit) }
        }
      }
    }
  }
  group.wait()

  guard let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset view was not initialized")
    return
  }
  var firstModelSet: Int?
  var firstModelClear: Int?
  for bit in 0..<bitCount {
    let set = bits.containsSeqCst(bit)
    if set, firstModelSet == nil { firstModelSet = bit }
    if !set, firstModelClear == nil { firstModelClear = bit }
  }
  let validAfterConcurrentChurn = bits.validate()
  #expect(bits.firstSetSeqCst() == firstModelSet)
  #expect(bits.firstClearSeqCst() == firstModelClear)
  #expect(validAfterConcurrentChurn)
}

/// Stress the propagation path that concurrent allocation maps hit hardest:
/// many processors repeatedly force bottom counter zero crossings whose
/// repairs contend in the shared upper summary lane. The final leaves are
/// authoritative, and after every mutator returns the full-width counter path
/// must have summed every zero/nonzero crossing.
@Test func atomicSummaryBitsetSameLaneStormLeavesExactQuiescentTrees() {
  // Eight leaf groups share one upper root lane. Half the processors hammer
  // the only candidate bit in otherwise empty bottom lane zero, exercising
  // set-present zero crossings; half hammer the one initially clear bit in
  // otherwise full bottom lane one, exercising clear-present zero crossings.
  // Both kinds of propagation contend through the same upper layout level.
  let bitCount = 4_096
  let threadCount = 8
  let iterations = 600
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  if let seedBits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  {
    for bit in 513..<1_024 { _ = seedBits.testAndSetSeqCst(bit) }
  }

  nonisolated(unsafe) let leafWords = allocation.leafWords
  nonisolated(unsafe) let summaryWords = allocation.summaryWords
  let group = DispatchGroup()
  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      defer { group.leave() }
      guard let bits = KernelAtomicSummaryBitset(
        words: leafWords, summary: summaryWords, bitCount: bitCount)
      else { return }
      for step in 0..<iterations {
        let bit = (thread & 1) == 0 ? 0 : 512
        if ((step + thread) & 1) == 0 {
          _ = bits.testAndSetSeqCst(bit)
        } else {
          _ = bits.testAndClearSeqCst(bit)
        }
      }
    }
  }
  group.wait()

  guard let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset view was not initialized")
    return
  }
  var firstModelSet: Int?
  var firstModelClear: Int?
  for bit in 0..<bitCount {
    let set = bits.containsSeqCst(bit)
    if set, firstModelSet == nil { firstModelSet = bit }
    if !set, firstModelClear == nil { firstModelClear = bit }
  }
  let validAfterStorm = bits.validate()
  #expect(bits.firstSetSeqCst() == firstModelSet)
  #expect(bits.firstClearSeqCst() == firstModelClear)
  #expect(validAfterStorm)
}

@Test func atomicSummaryBitsetClaimsAreUniqueAcrossContendingProcessors() {
  let bitCount = 1_025
  let threadCount = 4
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  let claimCounts = UnsafeMutablePointer<Int>.allocate(capacity: threadCount)
  claimCounts.initialize(repeating: 0, count: threadCount)
  defer { claimCounts.deallocate() }
  nonisolated(unsafe) let leafWords = allocation.leafWords
  nonisolated(unsafe) let summaryWords = allocation.summaryWords
  nonisolated(unsafe) let counts = claimCounts
  let group = DispatchGroup()

  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      guard let bits = KernelAtomicSummaryBitset(
        words: leafWords, summary: summaryWords, bitCount: bitCount)
      else {
        counts[thread] = -1
        group.leave()
        return
      }
      var claimed = 0
      if (thread & 1) == 0 {
        while bits.claimFirstClearAcqRel() != nil { claimed += 1 }
      } else {
        while bits.claimFirstClearSeqCst() != nil { claimed += 1 }
      }
      counts[thread] = claimed
      group.leave()
    }
  }
  group.wait()

  var total = 0
  for thread in 0..<threadCount { total += claimCounts[thread] }
  var quiescentExact = false
  if let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  {
    quiescentExact = bits.firstClearSeqCst() == nil && bits.validate()
  }
  // Successful clear-to-set transitions are serialized in the authoritative
  // leaf words. If two processors receive the same bit the total exceeds the
  // capacity; if a transition is lost the bitmap never reaches exhaustion.
  // Once every claimant has returned, the repaired clear tree must agree.
  #expect(total == bitCount && quiescentExact)
}

@Test func atomicSummaryBitsetPopulationQueriesCoverLeafBoundaryGeometries() {
  var exact = true
  for bitCount in [1, 2, 63, 64, 65, 511, 512, 513] {
    guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
      let bits = KernelAtomicSummaryBitset(
        words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
    else {
      Issue.record("atomic summary bitset boundary geometry was not initialized")
      return
    }
    defer { deallocateAtomicSummaryBitsetWords(allocation) }

    exact = exact && bits.countSetSeqCst() == 0
    exact = exact && bits.countClearSeqCst() == bitCount
    exact = exact && bits.rankClearSeqCst(before: bitCount) == bitCount
    exact = exact && bits.selectClearSeqCst(bitCount - 1) == bitCount - 1
    exact = exact && bits.testAndSetSeqCst(bitCount - 1) == false
    exact = exact && bits.countSetSeqCst() == 1
    exact = exact && bits.countClearSeqCst() == bitCount - 1
    exact = exact && bits.rankSetSeqCst(before: bitCount - 1) == 0
    exact = exact && bits.rankSetSeqCst(before: bitCount) == 1
    exact = exact && bits.rankClearSeqCst(before: bitCount) == bitCount - 1
    exact = exact && bits.selectSetSeqCst(0) == bitCount - 1
    exact = exact && bits.selectSetSeqCst(1) == nil
    exact = exact && bits.validate()
  }
  #expect(exact)
}

@Test func atomicSummaryBitsetPopulationQueriesAreExactAcrossPartialAndDeepTrees() {
  let bitCount = 10_003
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var exact = bits.countSetSeqCst() == 0
  exact = exact && bits.countClearSeqCst() == bitCount
  exact = exact && bits.rankSetSeqCst(before: -1) == nil
  exact = exact && bits.rankClearSeqCst(before: bitCount + 1) == nil
  exact = exact && bits.rankSetSeqCst(before: 0) == 0
  exact = exact && bits.rankClearSeqCst(before: bitCount) == bitCount
  exact = exact && bits.selectSetSeqCst(0) == nil
  exact = exact && bits.selectClearSeqCst(0) == 0
  exact = exact && bits.selectClearSeqCst(bitCount - 1) == bitCount - 1
  exact = exact && bits.selectClearSeqCst(bitCount) == nil

  var model = [Bool](repeating: false, count: bitCount)
  // This width gives the population trees three levels and leaves 19 valid
  // bits in the final partial word. The deterministic
  // churn crosses leaf and group boundaries and includes duplicate no-op
  // mutations, whose zero population deltas must not disturb either tree.
  for step in 0..<900 {
    let bit = (step * 137 + step / 7) % bitCount
    if step % 5 == 4 {
      let wasSet = bits.testAndClearSeqCst(bit)
      exact = exact && wasSet == model[bit]
      model[bit] = false
    } else {
      let wasSet = bits.testAndSetSeqCst(bit)
      exact = exact && wasSet == model[bit]
      model[bit] = true
    }
  }

  var setPositions: [Int] = []
  var clearPositions: [Int] = []
  var expectedSetRank = 0
  var expectedClearRank = 0
  for bit in 0..<bitCount {
    exact = exact && bits.rankSetSeqCst(before: bit) == expectedSetRank
    exact = exact && bits.rankClearSeqCst(before: bit) == expectedClearRank
    if model[bit] {
      setPositions.append(bit)
      expectedSetRank += 1
    } else {
      clearPositions.append(bit)
      expectedClearRank += 1
    }
  }
  exact = exact && bits.rankSetSeqCst(before: bitCount) == expectedSetRank
  exact = exact && bits.rankClearSeqCst(before: bitCount) == expectedClearRank
  exact = exact && bits.countSetSeqCst() == expectedSetRank
  exact = exact && bits.countClearSeqCst() == expectedClearRank
  exact = exact && expectedSetRank + expectedClearRank == bitCount

  for rank in 0..<setPositions.count {
    exact = exact && bits.selectSetSeqCst(rank) == setPositions[rank]
  }
  // Clear selection is checked exhaustively at both edges and densely enough
  // through the middle to cross every bottom group without making the test
  // quadratic in the bitmap width.
  if !clearPositions.isEmpty {
    exact = exact && bits.selectClearSeqCst(0) == clearPositions.first
    exact = exact && bits.selectClearSeqCst(clearPositions.count - 1) == clearPositions.last
    var rank = 0
    while rank < clearPositions.count {
      exact = exact && bits.selectClearSeqCst(rank) == clearPositions[rank]
      rank += 17
    }
  }
  exact = exact && bits.selectSetSeqCst(setPositions.count) == nil
  exact = exact && bits.selectClearSeqCst(clearPositions.count) == nil
  exact = exact && bits.validate()
  #expect(exact)
}

@Test func atomicSummaryBitsetExactRunPopulationTracksOwnershipChurn() {
  let bitCount = 4_197
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
    let bits = KernelAtomicSummaryBitset(
      words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  else {
    Issue.record("atomic summary bitset was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  var exact = true
  exact = exact && bits.claimRun(start: 61, length: 130)
  exact = exact && bits.countSetSeqCst() == 130
  exact = exact && bits.countClearSeqCst() == bitCount - 130
  exact = exact && bits.rankSetSeqCst(before: 61) == 0
  exact = exact && bits.rankSetSeqCst(before: 191) == 130
  exact = exact && bits.selectSetSeqCst(0) == 61
  exact = exact && bits.selectSetSeqCst(129) == 190
  exact = exact && bits.selectClearSeqCst(0) == 0
  exact = exact && bits.selectClearSeqCst(61) == 191

  exact = exact && bits.claimRun(start: bitCount - 67, length: 67)
  exact = exact && bits.countSetSeqCst() == 197
  exact = exact && bits.selectSetSeqCst(196) == bitCount - 1
  exact = exact && bits.rankClearSeqCst(before: bitCount) == bitCount - 197

  exact = exact && bits.clearRunRelease(start: 61, length: 130)
  exact = exact && bits.countSetSeqCst() == 67
  exact = exact && bits.countClearSeqCst() == bitCount - 67
  exact = exact && bits.rankSetSeqCst(before: bitCount - 67) == 0
  exact = exact && bits.selectSetSeqCst(0) == bitCount - 67
  exact = exact && bits.validate()
  #expect(exact)
}

@Test func atomicSummaryBitsetPopulationQueriesRemainInBoundsDuringMutationStorm() {
  let bitCount = 1_029
  let threadCount = 4
  let iterations = 240
  guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount) else {
    Issue.record("atomic summary bitset storage was not initialized")
    return
  }
  defer { deallocateAtomicSummaryBitsetWords(allocation) }

  let failures = UnsafeMutablePointer<Int>.allocate(capacity: threadCount)
  failures.initialize(repeating: 0, count: threadCount)
  defer { failures.deallocate() }
  nonisolated(unsafe) let leafWords = allocation.leafWords
  nonisolated(unsafe) let summaryWords = allocation.summaryWords
  nonisolated(unsafe) let failureCounts = failures
  let group = DispatchGroup()

  for thread in 0..<threadCount {
    group.enter()
    Thread.detachNewThread {
      defer { group.leave() }
      guard let bits = KernelAtomicSummaryBitset(
        words: leafWords, summary: summaryWords, bitCount: bitCount)
      else {
        failureCounts[thread] = -1
        return
      }
      var failed = 0
      for step in 0..<iterations {
        // Each processor owns a disjoint 64-bit mutation lane, while its
        // queries cross the whole shared index. The weakly consistent query
        // contract permits stale answers here, never an out-of-range bit or a
        // negative/over-capacity population.
        let ownedBit = thread * 128 + step % 64
        if ((step + thread) & 1) == 0 {
          _ = bits.testAndSetSeqCst(ownedBit)
        } else {
          _ = bits.testAndClearSeqCst(ownedBit)
        }
        let rankProbe = (step * 17 + thread * 31) % bitCount
        if let rank = bits.rankSetSeqCst(before: rankProbe) {
          if rank < 0 || rank > rankProbe { failed += 1 }
        } else {
          failed += 1
        }
        if let rank = bits.rankClearSeqCst(before: rankProbe) {
          if rank < 0 || rank > rankProbe { failed += 1 }
        } else {
          failed += 1
        }
        let setCount = bits.countSetSeqCst()
        let clearCount = bits.countClearSeqCst()
        if setCount < 0 || setCount > bitCount || clearCount < 0 || clearCount > bitCount {
          failed += 1
        }
        if let selected = bits.selectSetSeqCst(step % max(1, setCount)),
          selected < 0 || selected >= bitCount
        {
          failed += 1
        }
        if let selected = bits.selectClearSeqCst(step % max(1, clearCount)),
          selected < 0 || selected >= bitCount
        {
          failed += 1
        }
      }
      failureCounts[thread] = failed
    }
  }
  group.wait()

  var totalFailures = 0
  for thread in 0..<threadCount { totalFailures += failureCounts[thread] }
  var quiescentExact = false
  if let bits = KernelAtomicSummaryBitset(
    words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
  {
    quiescentExact = bits.countSetSeqCst() + bits.countClearSeqCst() == bitCount
      && bits.validate()
  }
  #expect(totalFailures == 0 && quiescentExact)
}

/// Benchmark: population-order rank and selection use the counter trees
/// rather than scanning leaf words. The large bitmap is thousands of times
/// wider while each query descends only a few additional constant-size levels.
@Test func atomicSummaryBitsetPopulationQueriesDoNotGrowWithCapacity() {
  let clock = ContinuousClock()
  let probes = 20_000
  func measure(bitCount: Int) -> Duration {
    guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
      let bits = KernelAtomicSummaryBitset(
        words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
    else {
      Issue.record("atomic summary bitset population benchmark storage was refused")
      return .zero
    }
    defer { deallocateAtomicSummaryBitsetWords(allocation) }
    let selected = bitCount - 1
    #expect(bits.testAndSetSeqCst(selected) == false)
    var best: Duration?
    for _ in 0..<5 {
      var hits = 0
      let elapsed = clock.measure {
        for _ in 0..<probes {
          if bits.rankSetSeqCst(before: selected) == 0 { hits += 1 }
          if bits.selectSetSeqCst(0) == selected { hits += 1 }
        }
      }
      #expect(hits == probes * 2)
      best = best.map { min($0, elapsed) } ?? elapsed
    }
    return best ?? .zero
  }

  let small = measure(bitCount: 64)
  let large = measure(bitCount: 1 << 22)
  print(
    "atomic summary bitset: \(probes) rank/select pairs in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(large < small * 30 + .milliseconds(15))
}

/// Benchmark: sparse first-set selection uses the tree rather than scanning
/// leaf words. The large bitmap is thousands of times wider while the lookup
/// descends only a few additional constant-size levels.
@Test func atomicSummaryBitsetSelectionDoesNotGrowWithCapacity() {
  let clock = ContinuousClock()
  let probes = 50_000
  func measure(bitCount: Int) -> Duration {
    guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
      let bits = KernelAtomicSummaryBitset(
        words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
    else {
      Issue.record("atomic summary bitset benchmark storage was refused")
      return .zero
    }
    defer { deallocateAtomicSummaryBitsetWords(allocation) }
    let selected = bitCount - 1
    #expect(bits.testAndSetSeqCst(selected) == false)
    var best: Duration?
    for _ in 0..<5 {
      var hits = 0
      let elapsed = clock.measure {
        for _ in 0..<probes {
          if bits.firstSetSeqCst() == selected { hits += 1 }
        }
      }
      #expect(hits == probes)
      best = best.map { min($0, elapsed) } ?? elapsed
    }
    return best ?? .zero
  }

  let small = measure(bitCount: 64)
  let large = measure(bitCount: 1 << 22)
  print(
    "atomic summary bitset: \(probes) sparse selections in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(large < small * 30 + .milliseconds(15))
}

/// Benchmark: repeated mutation repairs a bounded path of summary counters.
/// It must not scan the width of the bitmap.
@Test(.serialized) func atomicSummaryBitsetMutationDoesNotGrowWithCapacity() {
  let clock = ContinuousClock()
  let probes = 20_000
  func measure(bitCount: Int) -> Duration {
    guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
      let bits = KernelAtomicSummaryBitset(
        words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
    else {
      Issue.record("atomic summary bitset benchmark storage was refused")
      return .zero
    }
    defer { deallocateAtomicSummaryBitsetWords(allocation) }
    let selected = bitCount - 1
    var exact = true
    let elapsed = clock.measure {
      for _ in 0..<probes {
        exact = bits.testAndSetSeqCst(selected) != nil && exact
        exact = bits.testAndClearSeqCst(selected) != nil && exact
      }
    }
    #expect(exact)
    return elapsed
  }

  // Interleave the two extents so concurrently scheduled tests cannot make
  // only the long large-extent measurement absorb their processor pressure.
  var bestSmall: Duration?
  var bestLarge: Duration?
  for _ in 0..<5 {
    let smallElapsed = measure(bitCount: 64)
    let largeElapsed = measure(bitCount: 1 << 22)
    bestSmall = bestSmall.map { min($0, smallElapsed) } ?? smallElapsed
    bestLarge = bestLarge.map { min($0, largeElapsed) } ?? largeElapsed
  }
  let small = bestSmall ?? .zero
  let large = bestLarge ?? .zero
  print(
    "atomic summary bitset: \(probes) set/clear pairs in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(large < small * 30 + .milliseconds(15))
}

/// Benchmark: an exact cross-word claim and release touches the fixed number
/// of leaf words in the extent and one bounded repair path per word. It must
/// not scan unrelated leaves as the bitmap grows.
@Test func atomicSummaryBitsetExactRunMutationDoesNotGrowWithCapacity() {
  let clock = ContinuousClock()
  let probes = 10_000
  let length = 130
  func measure(bitCount: Int) -> Duration {
    guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
      let bits = KernelAtomicSummaryBitset(
        words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
    else {
      Issue.record("atomic summary bitset exact-run benchmark storage was refused")
      return .zero
    }
    defer { deallocateAtomicSummaryBitsetWords(allocation) }
    let start = bitCount - length
    var best: Duration?
    for _ in 0..<5 {
      var exact = true
      let elapsed = clock.measure {
        for _ in 0..<probes {
          exact = bits.claimRun(start: start, length: length) && exact
          exact = bits.clearRunRelease(start: start, length: length) && exact
        }
      }
      #expect(exact)
      best = best.map { min($0, elapsed) } ?? elapsed
    }
    let validAfterBenchmark = bits.validate()
    #expect(validAfterBenchmark)
    return best ?? .zero
  }

  let small = measure(bitCount: 4_096)
  let large = measure(bitCount: 1 << 22)
  print(
    "atomic summary bitset: \(probes) exact 130-bit claim/release pairs in \(small) at 4096 bits, \(large) at 4194304 bits")
  #expect(large < small * 30 + .milliseconds(15))
}

/// Benchmark: first-fit contiguous selection consults the clear-population
/// root before descending. Refusing a full bitmap therefore remains a bounded
/// tree probe rather than an unconditional scan of leaf storage. This does
/// not change the documented worst case of a maximally fragmented bitmap,
/// where many clear-bearing subtrees must be validated.
@Test func atomicSummaryBitsetFullFirstFitRefusalDoesNotGrowWithCapacity() {
  let clock = ContinuousClock()
  let probes = 20_000
  func measure(bitCount: Int) -> Duration {
    guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
      let bits = KernelAtomicSummaryBitset(
        words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
    else {
      Issue.record("atomic summary bitset first-fit benchmark storage was refused")
      return .zero
    }
    defer { deallocateAtomicSummaryBitsetWords(allocation) }
    let filled = bits.claimRun(start: 0, length: bitCount)
    #expect(filled)
    var exact = true
    let elapsed = clock.measure {
      for _ in 0..<probes {
        exact = bits.claimFirstClearRun(length: 2, alignment: 2) == nil && exact
      }
    }
    #expect(exact)
    return elapsed
  }

  // Interleave extents for the same reason as the mutation benchmark: host
  // processor pressure must not be attributed only to the wide measurement.
  var bestSmall: Duration?
  var bestLarge: Duration?
  for _ in 0..<5 {
    let smallElapsed = measure(bitCount: 64)
    let largeElapsed = measure(bitCount: 1 << 22)
    bestSmall = bestSmall.map { min($0, smallElapsed) } ?? smallElapsed
    bestLarge = bestLarge.map { min($0, largeElapsed) } ?? largeElapsed
  }
  let small = bestSmall ?? .zero
  let large = bestLarge ?? .zero
  print(
    "atomic summary bitset: \(probes) full first-fit refusals in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(large < small * 30 + .milliseconds(15))
}

/// Benchmark: first-fit claiming prunes quiescent fully allocated subtrees
/// through the clear-population tree rather than scanning their leaf words.
/// With the lower half of the bitmap claimed, the successful candidate sits
/// at the midpoint, so a scan that walked the allocated prefix leaf by leaf
/// would grow with the capacity ratio between the two shapes; pruning keeps
/// the claim-and-release round trip at the boundary path and the first clear
/// subtree instead.
@Test func atomicSummaryBitsetFirstFitClaimSkipsAllocatedSubtrees() {
  let clock = ContinuousClock()
  let probes = 2_000
  func measure(bitCount: Int) -> Duration {
    guard let allocation = allocateAtomicSummaryBitsetWords(bitCount: bitCount),
      let bits = KernelAtomicSummaryBitset(
        words: allocation.leafWords, summary: allocation.summaryWords, bitCount: bitCount)
    else {
      Issue.record("atomic summary bitset subtree-pruning benchmark storage was refused")
      return .zero
    }
    defer { deallocateAtomicSummaryBitsetWords(allocation) }
    let half = bitCount / 2
    // The noncopyable bitset cannot pass through the expectation macro's
    // copyable function-call surface, so the setup claim is checked as a
    // plain boolean.
    let prefixClaimed = bits.claimRun(start: 0, length: half)
    #expect(prefixClaimed)
    var exact = true
    var best: Duration?
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<probes {
          if bits.claimFirstClearRun(length: 64, alignment: 64) == half {
            exact = bits.clearRunRelease(start: half, length: 64) && exact
          } else {
            exact = false
          }
        }
      }
      best = best.map { min($0, elapsed) } ?? elapsed
    }
    #expect(exact)
    return best ?? .zero
  }

  // Interleave extents for the same reason as the refusal benchmark: host
  // processor pressure must not be attributed only to the wide measurement.
  var bestSmall: Duration?
  var bestLarge: Duration?
  for _ in 0..<5 {
    let smallElapsed = measure(bitCount: 4_096)
    let largeElapsed = measure(bitCount: 1 << 22)
    bestSmall = bestSmall.map { min($0, smallElapsed) } ?? smallElapsed
    bestLarge = bestLarge.map { min($0, largeElapsed) } ?? largeElapsed
  }
  let small = bestSmall ?? .zero
  let large = bestLarge ?? .zero
  print(
    "atomic summary bitset: \(probes) first-fit claims past a half-allocated prefix in \(small) at 4096 bits, \(large) at 4194304 bits")
  // The allocated prefix is 1,024 times wider in the large shape, so a leaf-
  // by-leaf walk of it would cost far more than this bound; pruning pays only
  // the deeper tree's boundary path.
  #expect(large < small * 24 + .milliseconds(10))
}
