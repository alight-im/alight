import Foundation
import TarwinArchAarch64
import Testing

@Test func mteModesDecodeFeatureRequirementsExactly() {
  let features: ArmOptionalProcessorFeatures = [.mte2, .mte3]
  #expect(features.contains(.mte2))
  #expect(features.contains(.mte3))
  #expect(ArmMTETagCheckMode.disabled.implemented(by: features))
  #expect(ArmMTETagCheckMode.synchronous.implemented(by: features))
  #expect(ArmMTETagCheckMode.asynchronous.implemented(by: features))
  #expect(ArmMTETagCheckMode.asymmetric.implemented(by: features))

  var mte2Only: ArmOptionalProcessorFeatures = [.mte2]
  #expect(!ArmMTETagCheckMode.asymmetric.implemented(by: mte2Only))
  #expect(ArmMTETagCheckMode.synchronous.implemented(by: mte2Only))
  mte2Only.remove(.mte2)
  #expect(!ArmMTETagCheckMode.synchronous.implemented(by: mte2Only))
  #expect(ArmMTETagCheckMode.disabled.implemented(by: mte2Only))

  #expect(
    armMTEUserTagCheckMode(for: .system, developmentBuild: false, machineWideFeatures: features)
      == .synchronous)
  #expect(
    armMTEUserTagCheckMode(for: .driver, developmentBuild: false, machineWideFeatures: features)
      == .synchronous)
  #expect(
    armMTEUserTagCheckMode(for: .application, developmentBuild: false, machineWideFeatures: features)
      == .asymmetric)
  #expect(
    armMTEUserTagCheckMode(for: .application, developmentBuild: true, machineWideFeatures: features)
      == .synchronous)
  #expect(
    armMTEUserTagCheckMode(for: .application, developmentBuild: false, machineWideFeatures: [.mte2])
      == .synchronous)
  #expect(
    armMTEUserTagCheckMode(for: .application, developmentBuild: false, machineWideFeatures: [])
      == .disabled)
}

@Test func taggedAddressesPreserveCanonicalSignAndLogicalTag() {
  let low: UInt64 = 0x0000_0000_1234_5000
  let tagged = try! #require(armMTETaggedAddress(low, tag: 9))
  #expect(tagged == 0x0900_0000_1234_5000)
  #expect(armMTEUntaggedAddress(tagged) == low)
  #expect(armMTETagOf(tagged) == 9)

  let high: UInt64 = 0xffff_8000_8000_0000
  let taggedHigh = try! #require(armMTETaggedAddress(high, tag: 7))
  #expect(taggedHigh == 0xf7ff_8000_8000_0000)
  #expect(armMTEUntaggedAddress(taggedHigh) == high)
  #expect(armMTETaggedAddress(low, tag: 16) == nil)
  #expect(armMTEReplacementTag(old: 3, random: 3) == 2)
  #expect(armMTEReplacementTag(old: 3, random: 0x7d) == 13)
}

@Test func mteGranuleSpansAndPackedCompressionAreExact() {
  #expect(armMTEGranuleSpan(address: 0x4000, count: 0) == ArmMTEGranuleSpan(first: 0, last: 0, count: 0))
  #expect(armMTEGranuleSpan(address: 0x4001, count: 15) == ArmMTEGranuleSpan(first: 0x4000, last: 0x4000, count: 1))
  #expect(armMTEGranuleSpan(address: 0x4001, count: 16) == ArmMTEGranuleSpan(first: 0x4000, last: 0x4010, count: 2))
  #expect(armMTEGranuleSpan(address: UInt64.max - 7, count: 16) == nil)

  #expect(armMTEPackedTagByteUpdate(current: 0xab, granuleIndex: 0, tag: 5) == 0xa5)
  #expect(armMTEPackedTagByteUpdate(current: 0xab, granuleIndex: 1, tag: 5) == 0x5b)
  #expect(armMTEPackedTagByteUpdate(current: 0, granuleIndex: 1024, tag: 0) == nil)
  #expect(armMTEPackedTagByteUpdate(current: 0, granuleIndex: 0, tag: 16) == nil)
  #expect(armMTEPackedTag(in: 0xd3, granuleIndex: 0) == 3)
  #expect(armMTEPackedTag(in: 0xd3, granuleIndex: 1) == 13)
  #expect(armMTEPackedTagStorageBytes(pages16KiB: 2) == 1024)
  #expect(armMTEPackedTagStorageBytes(pages16KiB: UInt64.max / 512 + 1) == nil)
}

@Test func tagCheckingControlWritesPreserveUnrelatedSystemControlBits() {
  var control: UInt64 = (UInt64(3) << 38) | (UInt64(3) << 40)
  control |= UInt64(1) << 42 | UInt64(1) << 43 | UInt64(0x5a5a_5a5a)

  let synchronous = armMTEUserTagCheckControlWrite(current: control, mode: .synchronous)
  #expect(armMTEUserTagCheckMode(of: synchronous) == .synchronous)
  #expect(synchronous & (UInt64(1) << 42) != 0)
  #expect((synchronous >> 38) & 3 == 1)
  #expect(armMTEKernelTagCheckMode(of: synchronous) == .asymmetric)

  let asymmetric = armMTEKernelTagCheckControlWrite(current: synchronous, mode: .asymmetric)
  #expect(armMTEKernelTagCheckMode(of: asymmetric) == .asymmetric)
  #expect(asymmetric & (UInt64(1) << 43) != 0)
  #expect((asymmetric >> 40) & 3 == 3)
  #expect(armMTEUserTagCheckMode(of: asymmetric) == .synchronous)

  let disabled = armMTEUserTagCheckControlWrite(current: asymmetric, mode: .disabled)
  #expect(armMTEUserTagCheckMode(of: disabled) == .disabled)
  #expect(disabled & (UInt64(1) << 42) == 0)
  #expect(disabled & UInt64(0x5a5a_5a5a) == UInt64(0x5a5a_5a5a))
}

@Test func taggedTranslationControlUsesDataOnlyTopByteInterpretation() {
  let written = armMTETranslationControlWrite(current: (UInt64(1) << 51) | (UInt64(1) << 57) | 0x1234)
  #expect(armMTETranslationControlMatches(written))
  #expect(written & (UInt64(1) << 37) != 0)
  #expect(written & (UInt64(1) << 38) != 0)
  #expect(written & (UInt64(1) << 51) == 0)
  #expect(written & (UInt64(1) << 52) != 0)
  #expect(written & (UInt64(1) << 57) == 0)
  #expect(written & (UInt64(1) << 58) != 0)
  #expect(!armMTETranslationControlMatches(0))
  #expect(!armMTETranslationControlMatches(written | (UInt64(1) << 51)))

  let hcr = armMTEHypervisorControlWrite(current: armEL2VHEHypervisorControl)
  #expect(hcr & (UInt64(1) << 56) != 0)
  #expect(hcr & armEL2VHEHypervisorControl == armEL2VHEHypervisorControl)
  #expect(armMTEHypervisorControlMatches(hcr))
  #expect(!armMTEHypervisorControlMatches(armEL2VHEHypervisorControl))
}

@Test func randomTagGenerationAndFaultStatusEncodingsAreValidated() {
  #expect(armMTERandomSeedValue(tag: 5, seed: 0x4321) == 0x432105)
  #expect(armMTERandomSeedValue(tag: 5, seed: 0) == nil)
  #expect(armMTERandomSeedValue(tag: 16, seed: 1) == nil)
  #expect(armMTERandomSeedFields(0x432105)?.tag == 5)
  #expect(armMTERandomSeedFields(0x432105)?.seed == 0x4321)
  #expect(armMTERandomSeedFields(UInt64(1) << 24) == nil)

  #expect(armMTEGenerationControl(excludedTagMask: 3, random: true) == 0x10003)
  #expect(armMTEGenerationControl(excludedTagMask: 3, random: false) == 3)
  #expect(armMTEGenerationControl(excludedTagMask: 0xffff, random: true) == nil)

  let both = try! #require(ArmMTETagFaultStatus(rawValue: 3))
  #expect(both.ttbr0Access)
  #expect(both.ttbr1Access)
  let userOnly = try! #require(ArmMTETagFaultStatus(rawValue: 1))
  #expect(userOnly.ttbr0Access)
  #expect(!userOnly.ttbr1Access)
  #expect(ArmMTETagFaultStatus(rawValue: 4) == nil)

  let encoded = armMTETagFaultSnapshot(user: userOnly, privileged: both)
  #expect(encoded == 0x301)
  let snapshot = try! #require(ArmMTETagFaultSnapshot(rawValue: encoded))
  #expect(snapshot.user == userOnly)
  #expect(snapshot.privileged == both)
  #expect(ArmMTETagFaultSnapshot(rawValue: 0) != nil)
  #expect(ArmMTETagFaultSnapshot(rawValue: 4) == nil)
  #expect(ArmMTETagFaultSnapshot(rawValue: 0x400) == nil)
}

@Test func exceptionControlBitsAreExactAndFeatureGated() {
  #expect(armMTEExceptionControl(kernelChecking: false, asynchronousUserChecking: false) == 0)
  #expect(armMTEExceptionControl(kernelChecking: true, asynchronousUserChecking: false) == 1)
  #expect(armMTEExceptionControl(kernelChecking: false, asynchronousUserChecking: true) == 2)
  #expect(armMTEExceptionControl(kernelChecking: true, asynchronousUserChecking: true) == 3)
  #expect(armMTEExceptionControlValid(3))
  #expect(!armMTEExceptionControlValid(4))
}

@Test func taggedMemoryAttributesAndLeavesAreDistinct() {
  #expect(armCacheMair == 0x0000_0000_0444_00ff)
  #expect(armTaggedCacheMair == 0x0000_00f0_0444_00ff)
  #expect(armTaggedMemoryAttrIndex == 4)

  let page = try! #require(requireNonZero(armUserTaggedPage(0x100_0000, write: true, execute: false, lpa2: false)))
  #expect(armStageOneLeafIsTaggedMemory(page))
  #expect(!armUserLeafMatchesCachePolicy(page, cachePolicy: .writeBack))
  #expect((page >> 2) & 7 == 4)
  let ordinary = try! #require(requireNonZero(armUserPage(0x100_0000, write: true, execute: false, lpa2: false)))
  #expect(!armStageOneLeafIsTaggedMemory(ordinary))
  #expect(armUserLeafMatchesCachePolicy(ordinary, cachePolicy: .writeBack))

  let block = try! #require(requireNonZero(armUserTaggedBlock32MiB(0x200_0000, write: true, execute: false, lpa2: false)))
  #expect(armStageOneLeafIsTaggedMemory(block))
  #expect((block >> 2) & 7 == 4)
  let kernel = try! #require(requireNonZero(armKernelTaggedDirectMapBlock32MiB(0)))
  #expect(armStageOneLeafIsTaggedMemory(kernel))
  #expect((kernel >> 2) & 7 == 4)
  #expect(kernel & (UInt64(1) << 53) != 0)
  #expect(kernel & (UInt64(1) << 54) != 0)
  #expect(armKernelTaggedDirectMapBlock32MiB(armBlock32MiBSize) != 0)
  #expect(armKernelTaggedDirectMapBlock32MiB(armBlock32MiBSize + 1) == 0)

  #expect(armUserTaggedPage(0x4001, write: false, execute: false, lpa2: false) == 0)
  #expect(armUserTaggedBlock32MiB(0x4001, write: false, execute: false, lpa2: false) == 0)
}

@Test func translationCompositionSelectsTaggedMAIRAndTCROnlyForMTE() {
  let baseline = try! #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48, asidBits: 16, layout: .direct,
      machineWideFeatures: []))
  #expect(baseline.memoryAttributes == armCacheMair)
  #expect(!armMTETranslationControlMatches(baseline.translationControl))

  let mte = try! #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48, asidBits: 16, layout: .direct,
      machineWideFeatures: [.mte2]))
  #expect(mte.memoryAttributes == armTaggedCacheMair)
  #expect(armMTETranslationControlMatches(mte.translationControl))
}

@Test func mteAssemblyDefinesExactOptionalPrimitiveEntryPoints() throws {
  let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let source = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TarwinArchAarch64Asm/Entry.S"), encoding: .utf8)
  let layout = try String(
    contentsOf: packageRoot.appendingPathComponent(
      "Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"), encoding: .utf8)
  for symbol in [
    "tarwin_aarch64_mte_read_rgsr", "tarwin_aarch64_mte_write_rgsr",
    "tarwin_aarch64_mte_read_gcr", "tarwin_aarch64_mte_write_gcr",
    "tarwin_aarch64_mte_read_tfsr_el2", "tarwin_aarch64_mte_write_tfsr_el2",
    "tarwin_aarch64_mte_read_tfsre0_el1", "tarwin_aarch64_mte_write_tfsre0_el1",
    "tarwin_aarch64_mte_write_tco", "tarwin_aarch64_mte_irg",
    "tarwin_aarch64_mte_load_granule_tag", "tarwin_aarch64_mte_store_granule_tag",
    "tarwin_aarch64_mte_zero_and_tag", "tarwin_aarch64_mte_save_page_tags",
    "tarwin_aarch64_mte_restore_page_tags",
  ] {
    #expect(source.contains(".globl \(symbol)"))
  }
  #expect(source.contains("msr tco, #0"))
  #expect(source.contains("tbz x13, #0, 21f"))
  #expect(source.contains("ldg x5, [x3]"))
  #expect(source.contains("stg x6, [x3]"))
  #expect(source.contains("stz2g x2, [x0], #32"))
  #expect(source.contains("dsb sy\n    isb\n    mrs x14, tfsre0_el1"))
  #expect(source.contains("mrs x16, tfsr_el2"))
  #expect(source.contains("msr tfsre0_el1, xzr"))
  #expect(source.contains("msr tfsr_el2, xzr"))
  #expect(source.contains("str x14, [x0, #TARWIN_CONTEXT_MTE_FAULTS]"))
  #expect(layout.contains(".equ TARWIN_CONTEXT_SIZE, 656"))
  #expect(source.contains(".arch_extension memtag"))
}

private func requireNonZero(_ value: UInt64) -> UInt64? {
  value == 0 ? nil : value
}
