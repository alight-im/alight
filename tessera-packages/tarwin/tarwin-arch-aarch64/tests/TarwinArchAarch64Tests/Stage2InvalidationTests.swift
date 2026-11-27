import TarwinArchAarch64
import Testing

@Test func stage2LeafAndRangeOperandsAreExactAndFailClosed() {
  let ipa: UInt64 = 1 << 20
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: ipa, inputAddressBits: 40) == ipa >> 12)
  #expect(armStage2TlbiOperand(.ipas2le1is, ipa: ipa, inputAddressBits: 40) == ipa >> 12)
  #expect(armStage2TlbiOperand(.ipas2le1is, ipa: ipa + 1, inputAddressBits: 40) == nil)
  #expect(armStage2TlbiOperand(.ipas2le1is, ipa: UInt64(1) << 40, inputAddressBits: 40) == nil)

  let operand = armStage2TlbiRangeOperand(
    .ripas2le1is, ipa: ipa, inputAddressBits: 40, scale: 0, num: 2)
  let expected = (UInt64(2) << 46) | (UInt64(2) << 39) | (ipa >> 14)
  #expect(operand == expected)
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2e1is, ipa: ipa, inputAddressBits: 40, scale: 0, num: 2) == expected)
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: ipa + 1, inputAddressBits: 40, scale: 0, num: 2) == nil)
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: ipa, inputAddressBits: 40, scale: 4, num: 2) == nil)
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: ipa, inputAddressBits: 40, scale: 0, num: 32) == nil)

  // Six pages starting at 2^40 − 6 pages exactly reach the end of a 40-bit
  // input space; one page later crosses it and is refused whole.
  let inputLimit = UInt64(1) << 40
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: inputLimit - 6 * 16384, inputAddressBits: 40,
      scale: 0, num: 2) != nil)
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: inputLimit - 5 * 16384, inputAddressBits: 40,
      scale: 0, num: 2) == nil)

  // The LPA2 range base is IPA[52:16], so a 16 KiB-aligned start that is not
  // also 64 KiB aligned cannot be encoded. Above the BADDR horizon the caller
  // must decompose to single pages rather than truncate the base.
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: ipa + 16384, inputAddressBits: 56, scale: 0, num: 2,
      usesLPA2RangeBase: true) == nil)
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: ipa, inputAddressBits: 56, scale: 0, num: 2,
      usesLPA2RangeBase: true)
      == (UInt64(2) << 46) | (UInt64(2) << 39) | (ipa >> 16))
  #expect(
    armStage2TlbiRangeOperand(
      .ripas2le1is, ipa: UInt64(1) << 51, inputAddressBits: 56, scale: 0, num: 2) == nil)
}

@Test func stage2InvalidationPlanDecomposesWithoutRoundingOutsideTheRequest() throws {
  let start: UInt64 = 1 << 20
  let pageCount = 133
  var plan = try #require(ArmStage2TlbiInvalidationPlan(
    startIPA: start, endIPA: start + UInt64(pageCount) * 16384,
    inputAddressBits: 40, leafOnly: true, rangeInstructionsAvailable: true))

  var cursor = start
  var rangeInstructions = 0
  var singleInstructions = 0
  var steps = 0
  while let step = plan.nextStep() {
    steps += 1
    switch step {
    case .single(let operation, let ipa, let operand):
      #expect(operation == .ipas2le1is)
      #expect(ipa == cursor)
      #expect(operand == armStage2TlbiOperand(.ipas2le1is, ipa: ipa, inputAddressBits: 40))
      cursor += 16384
      singleInstructions += 1
    case .range(let operation, let ipa, let pages, let scale, let num, let operand):
      #expect(operation == .ripas2le1is)
      #expect(ipa == cursor)
      #expect(pages % 2 == 0)
      #expect(
        operand == armStage2TlbiRangeOperand(
          .ripas2le1is, ipa: ipa, inputAddressBits: 40, scale: scale, num: num))
      cursor += pages * 16384
      rangeInstructions += 1
    }
    #expect(cursor <= start + UInt64(pageCount) * 16384)
  }
  #expect(cursor == start + UInt64(pageCount) * 16384)
  #expect(steps == 3)
  #expect(rangeInstructions == 2)
  #expect(singleInstructions == 1)

  #expect(ArmStage2TlbiInvalidationPlan(
    startIPA: start + 1, endIPA: start + 16384, inputAddressBits: 40,
    leafOnly: false, rangeInstructionsAvailable: true) == nil)
  #expect(ArmStage2TlbiInvalidationPlan(
    startIPA: start, endIPA: start, inputAddressBits: 40,
    leafOnly: false, rangeInstructionsAvailable: true) == nil)
  #expect(ArmStage2TlbiInvalidationPlan(
    startIPA: start, endIPA: (UInt64(1) << 40) + 16384, inputAddressBits: 40,
    leafOnly: false, rangeInstructionsAvailable: true) == nil)
}

@Test func stage2InvalidationPlanFallsBackExactlyWhenRangeIsUnavailable() throws {
  let start: UInt64 = 1 << 20
  let pages: UInt64 = 6
  var fallback = try #require(ArmStage2TlbiInvalidationPlan(
    startIPA: start, endIPA: start + pages * 16384, inputAddressBits: 40,
    leafOnly: false, rangeInstructionsAvailable: false))
  for index in 0..<pages {
    guard case .single(let operation, let ipa, let operand)? = fallback.nextStep() else {
      Issue.record("the mandatory stage-2 fallback produced a range or stopped early")
      return
    }
    #expect(operation == .ipas2e1is)
    #expect(ipa == start + index * 16384)
    #expect(operand == armStage2TlbiOperand(.ipas2e1is, ipa: ipa, inputAddressBits: 40))
  }
  #expect(fallback.isFinished)

  var evidencedFallback = try #require(ArmStage2TlbiInvalidationPlan(
    startIPA: start, endIPA: start + pages * 16384, inputAddressBits: 40,
    leafOnly: false, optionalFeatures: []))
  guard case .single? = evidencedFallback.nextStep() else {
    Issue.record("empty feature evidence did not select the stage-2 single-page fallback")
    return
  }

  var evidencedRange = try #require(ArmStage2TlbiInvalidationPlan(
    startIPA: start, endIPA: start + pages * 16384, inputAddressBits: 40,
    leafOnly: false, optionalFeatures: [.tlbiRange]))
  guard case .range? = evidencedRange.nextStep() else {
    Issue.record("TLBIRANGE evidence did not select a stage-2 range invalidation")
    return
  }

  // Above the non-LPA2 BADDR horizon the plan remains exact by using a single
  // broadcast rather than truncating the range operand to a lower alias.
  let high = UInt64(1) << 51
  var highPlan = try #require(ArmStage2TlbiInvalidationPlan(
    startIPA: high, endIPA: high + 2 * 16384, inputAddressBits: 56,
    leafOnly: true, rangeInstructionsAvailable: true))
  guard case .single(let highOperation, let highIPA, _)? = highPlan.nextStep() else {
    Issue.record("an unencodable stage-2 range base did not fall back to one page")
    return
  }
  #expect(highOperation == .ipas2le1is)
  #expect(highIPA == high)
}

@Test func stage2LPA2PlanReachesRangeAlignmentWithSinglePages() throws {
  let base: UInt64 = 1 << 20
  let start = base + 16384
  let end = start + 8 * 16384
  var plan = try #require(ArmStage2TlbiInvalidationPlan(
    startIPA: start, endIPA: end, inputAddressBits: 56,
    leafOnly: true, rangeInstructionsAvailable: true, usesLPA2RangeBase: true))

  var sequence: [ArmStage2TlbiInvalidationStep] = []
  while let step = plan.nextStep() { sequence.append(step) }
  #expect(sequence.count == 5)
  guard case .single(_, start, _)? = sequence.first else {
    Issue.record("an unaligned LPA2 range start did not begin with exact single pages")
    return
  }
  guard case .range(let operation, let ipa, let pages, _, _, _)? = sequence.dropFirst(3).first else {
    Issue.record("the first 64 KiB-aligned stage-2 boundary did not use a range")
    return
  }
  #expect(operation == .ripas2le1is)
  #expect(ipa == base + 4 * 16384)
  #expect(ipa & 0xffff == 0)
  #expect(pages == 4)
  guard case .single(_, end - 16384, _)? = sequence.last else {
    Issue.record("the odd final stage-2 page was rounded into a range")
    return
  }
}
