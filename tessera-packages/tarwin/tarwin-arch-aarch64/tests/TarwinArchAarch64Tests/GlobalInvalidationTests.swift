import TarwinArchAarch64
import Testing

@Test func stage1CanonicalRangeStaysInsideOneInputHalf() {
  let half48 = UInt64(1) << 48
  let upper48 = UInt64(0) &- half48
  #expect(armStage1CanonicalRange(start: 0, end: 16384, format: .bits48))
  #expect(armStage1CanonicalRange(start: half48 - 16384, end: half48, format: .bits48))
  #expect(armStage1CanonicalRange(start: upper48, end: 0, format: .bits48))
  #expect(armStage1CanonicalRange(start: UInt64.max & ~16383, end: 0, format: .bits48))
  #expect(!armStage1CanonicalRange(start: half48 - 16384, end: half48 + 16384, format: .bits48))
  #expect(!armStage1CanonicalRange(start: upper48 - 16384, end: upper48 + 16384, format: .bits48))
  #expect(!armStage1CanonicalRange(start: upper48, end: 16384, format: .bits48))
  #expect(!armStage1CanonicalRange(start: 0, end: 0, format: .bits48))

  let half52 = UInt64(1) << 52
  let upper52 = UInt64(0) &- half52
  // LPA2 widens only the kernel half: TTBR0 remains 48-bit, so the first
  // address above that boundary is still the noncanonical hole.
  #expect(armStage1CanonicalRange(start: half48 - 16384, end: half48, format: .bits52))
  #expect(!armStage1CanonicalRange(start: half48, end: half48 + 16384, format: .bits52))
  #expect(armStage1CanonicalRange(start: upper52, end: 0, format: .bits52))
  #expect(!armStage1CanonicalRange(start: upper52 - 16384, end: upper52 + 16384, format: .bits52))
  #expect(!armStage1CanonicalRange(start: half52 - 16384, end: half52 + 16384, format: .bits52))
}

@Test func allASIDStage1OperandsAreExactAndRejectNonzeroASIDs() throws {
  let upperBase = UInt64(0) &- (UInt64(1) << 48)
  let va = upperBase + 5 * 16384
  let fieldMask = (UInt64(1) << 44) - 1
  let single = try #require(armTlbiOperand(.vaale1is, va: va, asid: 0))
  #expect(single == (va >> 12) & fieldMask)
  #expect(armTlbiOperand(.vaae1is, va: va, asid: 0) == single)
  #expect(armTlbiOperand(.vaale1is, va: va, asid: 1) == nil)
  #expect(armTlbiOperand(.vaale1is, va: upperBase - 16384, asid: 0) == nil)
  #expect(armTlbiOperand(.vaale1is, va: va + 1, asid: 0) == nil)

  let range = try #require(armTlbiRangeOperand(
    .rvaale1is, va: upperBase, asid: 0, asidBits: 16, scale: 0, num: 0))
  #expect(range & (UInt64(0xffff) << 48) == 0)
  #expect(range & ((UInt64(1) << 37) - 1) == ((upperBase >> 14) & ((UInt64(1) << 37) - 1)))
  #expect(range & (UInt64(1) << 36) != 0)
  #expect(
    armTlbiRangeOperand(.rvaale1is, va: upperBase, asid: 1, asidBits: 16, scale: 0, num: 0) == nil)
  #expect(
    armTlbiRangeOperand(.rvale1is, va: upperBase, asid: 0, asidBits: 16, scale: 0, num: 0) != nil)
}

@Test func upperHalfInvalidationPlanUsesAllASIDFormsAndFinishesAtWrappedEnd() throws {
  let pageCount = 4 as UInt64
  let start = UInt64(0) &- pageCount * 16384
  var plan = try #require(ArmTlbiInvalidationPlan(
    startVA: start, endVA: 0, asid: 0, asidBits: 16, leafOnly: true,
    rangeInstructionsAvailable: false))
  #expect(plan.usesAllASIDs)
  for index in 0..<pageCount {
    guard case .single(let operation, let va, let operand)? = plan.nextStep() else {
      Issue.record("upper-half fallback did not produce a single-page invalidation")
      return
    }
    #expect(operation == .vaale1is)
    #expect(va == start + index * 16384)
    #expect(operand == ((va >> 12) & ((UInt64(1) << 44) - 1)))
  }
  #expect(plan.isFinished)
  #expect(plan.nextStep() == nil)

  let upperBase = UInt64(0) &- (UInt64(1) << 48)
  var rangePlan = try #require(ArmTlbiInvalidationPlan(
    startVA: upperBase, endVA: upperBase + 6 * 16384, asid: 0, asidBits: 16,
    leafOnly: false, rangeInstructionsAvailable: true))
  guard case .range(let rangeOperation, let rangeVA, let pages, _, _, _)? = rangePlan.nextStep() else {
    Issue.record("six upper-half pages did not produce one range invalidation")
    return
  }
  #expect(rangeOperation == .rvaae1is)
  #expect(rangeVA == upperBase)
  #expect(pages == 6)
  #expect(rangePlan.isFinished)
}

@Test func invalidationPlansRefuseTheCanonicalHoleAndUpperASIDs() {
  let half = UInt64(1) << 48
  let upperBase = UInt64(0) &- half
  #expect(
    ArmTlbiInvalidationPlan(
      startVA: upperBase - 16384, endVA: upperBase + 16384, asid: 0, asidBits: 16,
      leafOnly: true, rangeInstructionsAvailable: false) == nil)
  #expect(
    ArmTlbiInvalidationPlan(
      startVA: upperBase, endVA: upperBase + 16384, asid: 1, asidBits: 16,
      leafOnly: true, rangeInstructionsAvailable: false) == nil)
  #expect(
    ArmTlbiInvalidationPlan(
      startVA: half - 16384, endVA: half + 16384, asid: 7, asidBits: 16,
      leafOnly: true, rangeInstructionsAvailable: false) == nil)
  #expect(
    ArmTlbiInvalidationPlan(
      startVA: upperBase, endVA: upperBase + 16384, asid: 0, asidBits: 16,
      leafOnly: true, rangeInstructionsAvailable: false) != nil)
}

@Test func liveEditAtTheTopOfTheKernelHalfPublishesTheWrappedEnd() {
  guard case .pages(let start, let end, let leafOnly)? = armLiveEditInvalidation(
    virtual: UInt64.max, level: 3, leafOnly: true, global: true,
    rangeInstructionsAvailable: true)
  else {
    Issue.record("the final upper-half page did not produce a page invalidation")
    return
  }
  #expect(start == UInt64.max & ~16383)
  #expect(end == 0)
  #expect(leafOnly)

  let half52 = UInt64(1) << 52
  #expect(
    armLiveEditInvalidation(
      virtual: (UInt64(0) &- half52) - 1, level: 3, leafOnly: true, global: true,
      rangeInstructionsAvailable: true, format: .bits52) == nil)
}
