import KCore
import TarwinArchAarch64
import Testing

@Test func descriptorTests() {
  let rx = armUserPage(0x8000, write: false, execute: true, lpa2: false)
  #expect(rx == 0x0020_0000_0000_8fc3)
  #expect(armUserPage(0x8000, write: true, execute: true, lpa2: false) == 0)
  #expect(armUserPage(1, write: false, execute: false, lpa2: false) == 0)
  #expect(armUserPage(1 << 48, write: false, execute: false, lpa2: false) == 0)
  #expect(armWalkIndex(0x3ffc000, level: 3) == 2047)
  #expect(armWalkIndex(0x2000000, level: 2) == 1)
}

@Test func cachePolicyAttributes() {
  let base = armUserPage(0x8000, write: true, execute: false, lpa2: false)
  #expect(base == armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .writeBack))
  #expect(base & 0x1c == 0)
  let device = armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .device)
  #expect(device == base | (1 << 2))
  let combining = armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .writeCombining)
  #expect(combining == base | (2 << 2))
  let uncached = armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .uncached)
  #expect(uncached == base | (3 << 2))
  #expect(armUserPageCached(1, write: true, execute: false, lpa2: false, cachePolicy: .device) == 0)
  #expect(armUserPageCached(0x8000, write: true, execute: true, lpa2: false, cachePolicy: .device) == 0)
  #expect(armCacheMair & 0xff == 0xff)
  #expect((armCacheMair >> 8) & 0xff == 0x00)
  #expect((armCacheMair >> 16) & 0xff == 0x44)
  #expect((armCacheMair >> 24) & 0xff == 0x04)
  #expect(armUserLeafMatchesCachePolicy(base, cachePolicy: .writeBack))
  #expect(!armUserLeafMatchesCachePolicy(base, cachePolicy: .device))
  #expect(armUserLeafMatchesCachePolicy(device, cachePolicy: .device))
  #expect(armUserLeafMatchesCachePolicy(combining, cachePolicy: .writeCombining))
  #expect(armUserLeafMatchesCachePolicy(uncached, cachePolicy: .uncached))
  #expect(!armUserLeafMatchesCachePolicy(uncached, cachePolicy: .writeCombining))
  #expect(!armUserLeafMatchesCachePolicy(0, cachePolicy: .writeBack))
  let deviceBlock = armUserBlock32MiBCached(
    0x200_0000, write: true, execute: false, lpa2: false, cachePolicy: .device)
  #expect(deviceBlock != 0)
  #expect(deviceBlock & 3 == 1)
  #expect(armUserLeafMatchesCachePolicy(deviceBlock, cachePolicy: .device))
  #expect(!armUserLeafMatchesCachePolicy(deviceBlock, cachePolicy: .writeBack))
  #expect(armUserBlock32MiB(0x200_0000 + 0x1000, write: false, execute: false, lpa2: false) == 0)
  #expect(armUserBlock32MiB(0x200_0000, write: true, execute: true, lpa2: false) == 0)
}

@Test func tlbiOperandsAndStaleLeafInvalidation() {
  let va: UInt64 = 1 << 32
  #expect(armTlbiOperand(.vale1is, va: va, asid: 7) == (UInt64(7) << 48) | (va >> 12))
  #expect(armTlbiOperand(.vae1is, va: va + 1, asid: 7) == nil)
  #expect(armTlbiOperand(.aside1is, va: 0, asid: 7) == UInt64(7) << 48)
  #expect(armTlbiOperand(.aside1is, va: va, asid: 7) == nil)
  #expect(armTlbiOperand(.vmalle1is, va: 0, asid: 0) == 0)
  #expect(armTlbiOperand(.vmalle1is, va: va, asid: 0) == nil)
  #expect(armStage1NonLPA2CanonicalAddress(0))
  #expect(armStage1NonLPA2CanonicalAddress((UInt64(1) << 48) - 1))
  #expect(!armStage1NonLPA2CanonicalAddress(UInt64(1) << 48))
  #expect(armStage1NonLPA2CanonicalAddress(0xffff_0000_0000_0000))
  #expect(armStage1NonLPA2CanonicalAddress(UInt64.max))
  #expect(!armStage1NonLPA2CanonicalAddress(0xfffe_ffff_ffff_ffff))
  let highVA = UInt64(0xffff_8000_0000_4000)
  #expect(armTlbiOperand(.vae1is, va: highVA, asid: 7) != nil)
  #expect(armTlbiOperand(.vae1is, va: highVA, asid: 7) == 0x0007_0ff8_0000_0004)
  #expect(armTlbiOperand(.vae1is, va: UInt64(1) << 48, asid: 7) == nil)
  #expect(armTlbiOperandForASIDWidth(.vae1is, va: va, asid: 255, asidBits: 8) != nil)
  #expect(armTlbiOperandForASIDWidth(.vae1is, va: va, asid: 256, asidBits: 8) == nil)
  #expect(armTlbiOperandForASIDWidth(.vae1is, va: va, asid: 256, asidBits: 16) != nil)
  #expect(armTlbiOperandForASIDWidth(.vae1is, va: va, asid: 1, asidBits: 12) == nil)
  let leaf = armUserPageCached(0x40000, write: true, execute: false, lpa2: false, cachePolicy: .writeBack)
  #expect(armStaleLeafInvalidation(leaf: leaf, va: va, asid: 7, cachePolicy: .writeBack, publishedGeneration: 3, currentGeneration: 3) == nil)
  #expect(armStaleLeafInvalidation(leaf: leaf, va: va, asid: 7, cachePolicy: .writeBack, publishedGeneration: 3, currentGeneration: 4) == nil)
  let stale = armStaleLeafInvalidation(leaf: leaf, va: va, asid: 7, cachePolicy: .device, publishedGeneration: 3, currentGeneration: 4)
  #expect(stale?.0 == .vale1is && stale?.1 == (UInt64(7) << 48) | (va >> 12))
}

@Test func tlbiRangeOperandsAreExactAndFailClosed() {
  let va: UInt64 = 1 << 32
  let operand = armTlbiRangeOperand(
    .rvale1is, va: va, asid: 7, asidBits: 16, scale: 0, num: 2)
  let expected = (UInt64(7) << 48) | (UInt64(2) << 46) | (UInt64(2) << 39) | (va >> 14)
  #expect(operand == expected)
  #expect(armTlbiRangePageCount(scale: 0, num: 2) == 6)
  #expect(armTlbiRangePageCount(scale: 3, num: 31) == 2_097_152)
  #expect(armTlbiRangeOperand(.rvae1is, va: va, asid: 7, asidBits: 16, scale: 0, num: 2) == expected)
  #expect(armTlbiRangeOperand(.rvale1is, va: va + 1, asid: 7, asidBits: 16, scale: 0, num: 2) == nil)
  #expect(armTlbiRangeOperand(.rvale1is, va: va, asid: 256, asidBits: 8, scale: 0, num: 2) == nil)
  #expect(armTlbiRangeOperand(.rvale1is, va: va, asid: 256, asidBits: 16, scale: 0, num: 2) != nil)
  #expect(armTlbiRangeOperand(.rvale1is, va: va, asid: 7, asidBits: 0, scale: 0, num: 2) == nil)
  #expect(armTlbiRangeOperand(.rvale1is, va: va, asid: 7, asidBits: 16, scale: 4, num: 2) == nil)
  #expect(armTlbiRangeOperand(.rvale1is, va: va, asid: 7, asidBits: 16, scale: 0, num: 32) == nil)

  let nearTop = (UInt64(1) << 48) - 5 * 16384
  #expect(armTlbiRangeOperand(.rvale1is, va: nearTop, asid: 1, asidBits: 16, scale: 0, num: 2) == nil)
  let exactlyTop = (UInt64(1) << 48) - 6 * 16384
  #expect(armTlbiRangeOperand(.rvale1is, va: exactlyTop, asid: 1, asidBits: 16, scale: 0, num: 2) != nil)
}

@Test func tlbiInvalidationPlanDecomposesWithoutRoundingOutsideTheRequest() throws {
  let start: UInt64 = 1 << 32
  var six = try #require(ArmTlbiInvalidationPlan(
    startVA: start, endVA: start + 6 * 16384, asid: 7, asidBits: 16, leafOnly: true, rangeInstructionsAvailable: true))
  guard case .range(let operation, let rangeVA, let pageCount, let scale, let num, let operand)? = six.nextStep() else {
    Issue.record("six pages did not produce one range invalidation")
    return
  }
  #expect(operation == .rvale1is)
  #expect(rangeVA == start)
  #expect(pageCount == 6)
  #expect(scale == 0)
  #expect(num == 2)
  #expect(operand == armTlbiRangeOperand(.rvale1is, va: start, asid: 7, asidBits: 16, scale: 0, num: 2))
  #expect(six.isFinished)
  #expect(six.nextStep() == nil)

  let pageCount133 = 133
  var plan = try #require(ArmTlbiInvalidationPlan(
    startVA: start, endVA: start + UInt64(pageCount133) * 16384,
    asid: 7, asidBits: 16, leafOnly: false, rangeInstructionsAvailable: true))
  var cursor = start
  var rangeInstructions = 0
  var singleInstructions = 0
  var steps = 0
  while let step = plan.nextStep() {
    steps += 1
    switch step {
    case .single(let operation, let virtualAddress, let operand):
      #expect(operation == .vae1is)
      #expect(virtualAddress == cursor)
      #expect(operand == armTlbiOperand(.vae1is, va: cursor, asid: 7))
      cursor += 16384
      singleInstructions += 1
    case .range(let operation, let virtualAddress, let pages, _, _, _):
      #expect(operation == .rvae1is)
      #expect(virtualAddress == cursor)
      #expect(pages % 2 == 0)
      cursor += pages * 16384
      rangeInstructions += 1
    }
    #expect(cursor <= start + UInt64(pageCount133) * 16384)
  }
  #expect(cursor == start + UInt64(pageCount133) * 16384)
  #expect(steps == 3)
  #expect(rangeInstructions == 2)
  #expect(singleInstructions == 1)

  #expect(ArmTlbiInvalidationPlan(startVA: start + 1, endVA: start + 16384, asid: 7, asidBits: 16, leafOnly: false, rangeInstructionsAvailable: true) == nil)
  #expect(ArmTlbiInvalidationPlan(startVA: start, endVA: start, asid: 7, asidBits: 16, leafOnly: false, rangeInstructionsAvailable: true) == nil)
  #expect(ArmTlbiInvalidationPlan(startVA: start, endVA: start + 16384, asid: 256, asidBits: 8, leafOnly: false, rangeInstructionsAvailable: true) == nil)
}

@Test func tlbiInvalidationPlanFallsBackWhenRangeFeatureIsAbsent() throws {
  let start: UInt64 = 1 << 32
  let pages: UInt64 = 6
  var fallback = try #require(ArmTlbiInvalidationPlan(
    startVA: start, endVA: start + pages * 16384, asid: 7, asidBits: 16,
    leafOnly: true, rangeInstructionsAvailable: false))
  #expect(!fallback.rangeInstructionsAvailable)
  for index in 0..<pages {
    guard case .single(let operation, let va, let operand)? = fallback.nextStep() else {
      Issue.record("the mandatory fallback produced a range or stopped early")
      return
    }
    #expect(operation == .vale1is)
    #expect(va == start + index * 16384)
    #expect(operand == armTlbiOperand(.vale1is, va: va, asid: 7))
  }
  #expect(fallback.isFinished)

  var evidencedFallback = try #require(ArmTlbiInvalidationPlan(
    startVA: start, endVA: start + pages * 16384, asid: 7, asidBits: 16,
    leafOnly: true, optionalFeatures: []))
  #expect(!evidencedFallback.rangeInstructionsAvailable)
  guard case .single? = evidencedFallback.nextStep() else {
    Issue.record("empty feature evidence did not select the single-page fallback")
    return
  }

  var evidencedRange = try #require(ArmTlbiInvalidationPlan(
    startVA: start, endVA: start + pages * 16384, asid: 7, asidBits: 16,
    leafOnly: true, optionalFeatures: [.tlbiRange]))
  #expect(evidencedRange.rangeInstructionsAvailable)
  guard case .range? = evidencedRange.nextStep() else {
    Issue.record("TLBIRANGE evidence did not select a range invalidation")
    return
  }
}

@Test func tlbiInvalidationPlanKeepsLargeUnmapInstructionCountBounded() throws {
  // One TiB is 67,108,864 sixteen-KiB pages. A per-page shootdown would issue
  // that many broadcasts; the range encoding covers 2,097,152 pages per
  // instruction at SCALE=3,NUM=31, so the exact decomposition is 32 steps.
  let start: UInt64 = 1 << 32
  let oneTiB = UInt64(1) << 40
  var plan = try #require(ArmTlbiInvalidationPlan(
    startVA: start, endVA: start + oneTiB, asid: 9, asidBits: 16, leafOnly: true, rangeInstructionsAvailable: true))
  var steps = 0
  var coveredBytes: UInt64 = 0
  while let step = plan.nextStep() {
    steps += 1
    guard case .range(_, _, let pages, let scale, let num, _) = step else {
      Issue.record("an aligned one-TiB range produced a non-range step")
      return
    }
    #expect(scale == 3)
    #expect(num == 31)
    coveredBytes += pages << 14
  }
  #expect(steps == 32)
  #expect(coveredBytes == oneTiB)
  #expect(plan.isFinished)
}

@Test func stage2TlbiOperands() {
  let ipa: UInt64 = 1 << 20
  #expect(armStage2InputAddressBitsValid(25))
  #expect(armStage2InputAddressBitsValid(56))
  #expect(!armStage2InputAddressBitsValid(24))
  #expect(!armStage2InputAddressBitsValid(57))
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: ipa, inputAddressBits: 36) == ipa >> 12)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: ipa + 1, inputAddressBits: 36) == nil)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: 0, inputAddressBits: 36) == 0)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: UInt64(1) << 36, inputAddressBits: 36) == nil)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: (UInt64(1) << 36) - 16384, inputAddressBits: 36) != nil)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: UInt64(1) << 36, inputAddressBits: 48) != nil)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: (UInt64(1) << 56) - 16384, inputAddressBits: 56) == 0x0000_0fff_ffff_fffc)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: ipa, inputAddressBits: 24) == nil)
  #expect(armStage2TlbiOperand(.vmalls12e1is, ipa: 0, inputAddressBits: 36) == 0)
  #expect(armStage2TlbiOperand(.vmalls12e1is, ipa: ipa, inputAddressBits: 36) == nil)
}
