import TarwinArchAarch64
import Testing

private func guestControl(
  input: UInt8 = 36,
  output: UInt8 = 40,
  format: ArmStage2DescriptorFormat = .bits48,
  features: ArmOptionalProcessorFeatures = []
) -> ArmStage2TranslationControl? {
  ArmStage2TranslationControl(
    inputAddressBits: input, outputAddressBits: output, vmidBits: 8,
    format: format, hardwareAccessFlag: false, hardwareDirtyState: false,
    optionalFeatures: features)
}

@Test func armGuestTranslationContextIsTheExactControlRootAndVMID() throws {
  let control = try #require(guestControl())
  let context = try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 0xa5))
  #expect(context.vttbr == (UInt64(0xa5) << 48) | 0x4000)
  #expect(context.control == control)
  #expect(!context.usesLPA2RangeBase)

  // VMID zero is architecturally valid on AArch64 because the invalidation
  // context match still names the complete VTTBR rather than encoding a
  // wildcard VMID operand.
  #expect(ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 0) != nil)
  #expect(ArmGuestTranslationContext(control: control, physicalRoot: 0x4001, vmid: 1) == nil)
  #expect(ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 0x100) == nil)
}

@Test func armGuestShootdownAdmissionUsesTheContextInputWidth() throws {
  let control = try #require(guestControl())
  let context = try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 7))
  let start: UInt64 = 1 << 20
  let end = start + 6 * 16384

  let shootdown = try #require(
    ArmGuestShootdown(
      .pages(startIPA: start, endIPA: end, leafOnly: false),
      context: context, rangeInstructionsAvailable: false))
  #expect(shootdown.context == context)
  #expect(!shootdown.rangeInstructionsAvailable)

  #expect(
    ArmGuestShootdown(
      .pages(startIPA: start + 1, endIPA: end, leafOnly: false),
      context: context, rangeInstructionsAvailable: false) == nil)
  #expect(
    ArmGuestShootdown(
      .pages(startIPA: end, endIPA: start, leafOnly: false),
      context: context, rangeInstructionsAvailable: false) == nil)
  #expect(
    ArmGuestShootdown(
      .pages(startIPA: start, endIPA: (UInt64(1) << 36) + 16384, leafOnly: false),
      context: context, rangeInstructionsAvailable: false) == nil)
}

@Test func armGuestShootdownPlanIsExactWithAndWithoutTLBIRANGE() throws {
  let control = try #require(guestControl())
  let context = try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 7))
  let start: UInt64 = 1 << 20
  let end = start + 6 * 16384

  let fallback = try #require(
    ArmGuestShootdown(
      .pages(startIPA: start, endIPA: end, leafOnly: true),
      context: context, rangeInstructionsAvailable: false))
  var fallbackPlan = try #require(fallback.invalidationPlan())
  for page in 0..<UInt64(6) {
    guard case .single(let operation, let ipa, _)? = fallbackPlan.nextStep() else {
      Issue.record("single-page fallback did not produce exactly six single steps")
      return
    }
    #expect(operation == .ipas2le1is)
    #expect(ipa == start + page * 16384)
  }
  #expect(fallbackPlan.isFinished)

  let ranged = try #require(
    ArmGuestShootdown(
      .pages(startIPA: start, endIPA: end, leafOnly: true),
      context: context, rangeInstructionsAvailable: true))
  var rangePlan = try #require(ranged.invalidationPlan())
  guard case .range(let operation, let ipa, let pages, _, _, _)? = rangePlan.nextStep() else {
    Issue.record("TLBIRANGE evidence did not produce one exact six-page range")
    return
  }
  #expect(operation == .ripas2le1is)
  #expect(ipa == start)
  #expect(pages == 6)
  #expect(rangePlan.isFinished)
}

@Test func armGuestShootdownDerivesTheLPA2RangeEncodingFromTheContext() throws {
  let features = ArmOptionalProcessorFeatures([.lpa2Stage2])
  let control = try #require(
    guestControl(input: 51, output: 52, format: .bits52, features: features))
  let context = try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4_0000, vmid: 3))
  #expect(context.usesLPA2RangeBase)

  // Start one 16 KiB page after a 64 KiB boundary. The first exact steps are
  // single pages until the LPA2 range base can represent the address.
  let base: UInt64 = 1 << 20
  let start = base + 16384
  let end = start + 8 * 16384
  let shootdown = try #require(
    ArmGuestShootdown(
      .pages(startIPA: start, endIPA: end, leafOnly: true),
      context: context, rangeInstructionsAvailable: true))
  var plan = try #require(shootdown.invalidationPlan())
  guard case .single? = plan.nextStep() else {
    Issue.record("an unaligned LPA2 range start did not begin with a single page")
    return
  }
}

@Test func armGuestWholeContextInvalidationHasNoPagePlan() throws {
  let control = try #require(guestControl())
  let context = try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 7))
  let shootdown = try #require(
    ArmGuestShootdown(.context, context: context, rangeInstructionsAvailable: false))
  #expect(shootdown.extent == .context)
  #expect(shootdown.invalidationPlan() == nil)
}

private func shootdownCPU(tlbiRange: Bool) -> ArmProcessorFeatures {
  let fields = [
    (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
    (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1),
    (4, 20, 2), (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1),
    (7, 8, 1), (7, 20, 2), (8, 32, 1),
  ]
  var words = [UInt64](repeating: 0, count: 17)
  words[0] = 8
  words[9] = 62_500_000
  for (row, shift, value) in fields { words[row] |= UInt64(value) << shift }
  if tlbiRange { words[3] |= UInt64(2) << 56 }
  return words.withUnsafeBufferPointer { ArmProcessorFeatures($0)! }
}

@Test func armGuestShootdownMachineEvidenceIntersectsTLBIRANGE() throws {
  let control = try #require(guestControl())
  let context = try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 7))
  let extent = ArmGuestShootdownExtent.pages(
    startIPA: 1 << 20, endIPA: (1 << 20) + 2 * 16384, leafOnly: false)

  var uniform = ArmProcessorSetFeatures()
  uniform.insert(shootdownCPU(tlbiRange: true))
  uniform.insert(shootdownCPU(tlbiRange: true))
  #expect(ArmGuestShootdown(extent, context: context, machine: uniform)?.rangeInstructionsAvailable == true)

  var intersected = ArmProcessorSetFeatures()
  intersected.insert(shootdownCPU(tlbiRange: true))
  intersected.insert(shootdownCPU(tlbiRange: false))
  #expect(ArmGuestShootdown(extent, context: context, machine: intersected)?.rangeInstructionsAvailable == false)

  let empty = ArmProcessorSetFeatures()
  #expect(ArmGuestShootdown(extent, context: context, machine: empty) == nil)
}

@Test func armGuestShootdownRecordStartsWithoutAnOutcome() throws {
  let control = try #require(guestControl())
  let context = try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: 7))
  let shootdown = try #require(
    ArmGuestShootdown(.context, context: context, rangeInstructionsAvailable: false))
  let record = ArmGuestShootdownRecord(shootdown)
  #expect(record.outcome() == nil)
  #expect(record.shootdown == shootdown)
}
