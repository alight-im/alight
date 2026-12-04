import TarwinArchAarch64
import Testing

@Test func vheHypervisorControlSelectsHostEL2AndAArch64Users() {
  #expect(armEL2VHEHypervisorControl == (1 << 34) | (1 << 31) | (1 << 27))
  // No lower-hypervisor virtualization, event trapping, memory virtualization
  // or optional feature control is inherited implicitly.
  #expect(armEL2VHEHypervisorControl & ((1 << 0) | (1 << 26) | (1 << 18) | (1 << 3)) == 0)
}

@Test func kernelRootTTBR1CarriesNoASIDAndRejectsInvalidFrames() {
  #expect(armKernelRootTTBR1Value(physicalRoot: 0x8000) == 0x8000)
  #expect(armKernelRootTTBR1Value(physicalRoot: 0) == nil)
  #expect(armKernelRootTTBR1Value(physicalRoot: 0x8001) == nil)
  #expect(armKernelRootTTBR1Value(physicalRoot: 1 << 48) == nil)
}

@Test func directTranslationControlMatchesFixedVHEEncoding() throws {
  let plain = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .direct,
      machineWideFeatures: []
    )
  )
  #expect(plain.translationControl == 0x57510b510)
  #expect(plain.translationControl2 == nil)
  #expect(plain.memoryAttributes == armCacheMair)
  #expect(plain.permissionIndirection == nil)
  #expect(plain.userPermissionIndirection == nil)
  #expect(plain.physicalOutputBits == 48)

  let wide = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 52,
      asidBits: 16,
      layout: .direct,
      machineWideFeatures: [.translationControl2]
    )
  )
  #expect(wide.translationControl == 0x57510b510 | (1 << 36))
  #expect(wide.translationControl2 == 0)
  #expect(wide.physicalOutputBits == 48)
}

@Test func guardedTranslationControlRequiresTCR2AndS1PIE() throws {
  let features: ArmOptionalProcessorFeatures = [.translationControl2, .stage1PermissionIndirection]
  let guarded = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 44,
      asidBits: 8,
      layout: .guarded,
      machineWideFeatures: features
    )
  )
  #expect(guarded.translationControl >> 32 & 7 == 4)
  #expect(guarded.translationControl2 == 2)
  #expect(guarded.permissionIndirection == ArmPermissionLayout.pir)
  #expect(guarded.userPermissionIndirection == ArmPermissionLayout.pire0)

  #expect(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 44,
      asidBits: 8,
      layout: .guarded,
      machineWideFeatures: [.translationControl2]
    ) == nil
  )
  #expect(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 44,
      asidBits: 8,
      layout: .guarded,
      machineWideFeatures: [.stage1PermissionIndirection]
    ) == nil
  )
}

@Test func translationControlRejectsUnsupportedWidthsAndUnknownPhysicalSizes() {
  for physical: UInt8 in [0, 31, 33, 41, 43, 45, 53, 56] {
    #expect(
      ArmEL2TranslationConfiguration(
        physicalAddressBits: physical,
        asidBits: 8,
        layout: .direct,
        machineWideFeatures: []
      ) == nil
    )
  }
  #expect(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 12,
      layout: .direct,
      machineWideFeatures: []
    ) == nil
  )
}

@Test func hardwareAccessUpdateFollowsMachineWideEvidence() throws {
  let updated = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .direct,
      machineWideFeatures: [.hardwareAccessFlag]
    )
  )
  #expect(updated.translationControl == 0x57510b510 | ArmHardwareTranslationControl.accessFlagBit)
  #expect(updated.translationControl & ArmHardwareTranslationControl.dirtyStateBit == 0)
  #expect(updated.hardwareAccessUpdate)

  let guardedAccess = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .guarded,
      machineWideFeatures: [
        .translationControl2, .stage1PermissionIndirection, .hardwareAccessFlag,
      ]
    )
  )
  #expect(guardedAccess.translationControl & ArmHardwareTranslationControl.accessFlagBit != 0)
  #expect(guardedAccess.translationControl & ArmHardwareTranslationControl.dirtyStateBit == 0)
  #expect(guardedAccess.hardwareAccessUpdate)

  let software = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .direct,
      machineWideFeatures: []
    )
  )
  #expect(!software.hardwareAccessUpdate)
  #expect(software.translationControl & ArmHardwareTranslationControl.accessFlagBit == 0)

  let dirty = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .direct,
      machineWideFeatures: [.hardwareAccessFlag, .hardwareDirtyState]
    )
  )
  #expect(dirty.translationControl & ArmHardwareTranslationControl.accessFlagBit != 0)
  #expect(dirty.translationControl & ArmHardwareTranslationControl.dirtyStateBit != 0)
  #expect(dirty.hardwareDirtyUpdate)

  let guardedDirty = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .guarded,
      machineWideFeatures: [
        .translationControl2, .stage1PermissionIndirection,
        .hardwareAccessFlag, .hardwareDirtyState,
      ]
    )
  )
  #expect(guardedDirty.translationControl & ArmHardwareTranslationControl.accessFlagBit != 0)
  #expect(guardedDirty.translationControl & ArmHardwareTranslationControl.dirtyStateBit == 0)
  #expect(!guardedDirty.hardwareDirtyUpdate)

  // Dirty-state evidence without the architecturally paired access-flag
  // evidence is malformed, not a dirty-only mode.
  #expect(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .direct,
      machineWideFeatures: [.hardwareDirtyState]
    ) == nil
  )

  let rewritten = armHardwareAccessFlagUpdateWrite(
    current: 0x57510b510 | ArmHardwareTranslationControl.accessFlagBit
      | ArmHardwareTranslationControl.dirtyStateBit,
    enabled: false)
  #expect(rewritten == 0x57510b510)
  let exactDirty = armHardwareAccessFlagUpdateWrite(
    current: 0x57510b510, enabled: true, dirtyEnabled: true)
  #expect(
    exactDirty == 0x57510b510 | ArmHardwareTranslationControl.accessFlagBit
      | ArmHardwareTranslationControl.dirtyStateBit)
  let malformedDirtyOnly = armHardwareAccessFlagUpdateWrite(
    current: 0x57510b510, enabled: false, dirtyEnabled: true)
  #expect(malformedDirtyOnly == 0x57510b510)
}

@Test func permissionOverlayEnablementFollowsMachineWideEvidence() throws {
  let directOverlay = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .direct,
      machineWideFeatures: [.translationControl2, .stage1PermissionOverlay]
    )
  )
  #expect(directOverlay.translationControl2 == ArmPermissionOverlay.translationControlEnable)

  let guardedOverlay = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .guarded,
      machineWideFeatures: [
        .translationControl2, .stage1PermissionIndirection, .stage1PermissionOverlay,
      ]
    )
  )
  #expect(guardedOverlay.translationControl2 == 2 | ArmPermissionOverlay.translationControlEnable)

  // The user overlay is composition policy and never boot state, whatever the
  // machine reports, and overlay evidence without FEAT_TCR2 enables nothing.
  let directTCR2 = try #require(directOverlay.translationControl2)
  let guardedTCR2 = try #require(guardedOverlay.translationControl2)
  #expect(directTCR2 & ArmPermissionOverlay.userTranslationControlEnable == 0)
  #expect(guardedTCR2 & ArmPermissionOverlay.userTranslationControlEnable == 0)
  let inconsistent = try #require(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 48,
      asidBits: 8,
      layout: .direct,
      machineWideFeatures: [.stage1PermissionOverlay]
    )
  )
  #expect(inconsistent.translationControl2 == nil)
}
