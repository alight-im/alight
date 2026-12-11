import Testing

@testable import TarwinArchAarch64

private func systemCapabilities(
  physicalBits: UInt8 = 48,
  asidBits: UInt8 = 16,
  features: ArmOptionalProcessorFeatures = []
) -> ArmGuestSystemCapabilities {
  guard let capabilities = ArmGuestSystemCapabilities(
    guestPhysicalBits: physicalBits, asidBits: asidBits, features: features)
  else {
    Issue.record("invalid test capabilities")
    fatalError()
  }
  return capabilities
}

private func systemWords() -> InlineArray<23, UInt64> {
  ArmGuestSystemState().words
}

@Test func capabilitiesAdmitOnlyMachineRepresentableWidths() {
  #expect(ArmGuestSystemCapabilities(
    guestPhysicalBits: 32, asidBits: 8, features: []) != nil)
  #expect(ArmGuestSystemCapabilities(
    guestPhysicalBits: 52, asidBits: 16, features: []) != nil)
  #expect(ArmGuestSystemCapabilities(
    guestPhysicalBits: 31, asidBits: 8, features: []) == nil)
  #expect(ArmGuestSystemCapabilities(
    guestPhysicalBits: 53, asidBits: 8, features: []) == nil)
  #expect(ArmGuestSystemCapabilities(
    guestPhysicalBits: 48, asidBits: 0, features: []) == nil)
  #expect(ArmGuestSystemCapabilities(
    guestPhysicalBits: 48, asidBits: 12, features: []) == nil)
}

@Test func resetStateIsValidAndCopiesExactly() {
  let capabilities = systemCapabilities()
  let state = ArmGuestSystemState()
  #expect(ArmGuestSystemState.valid(state.words, capabilities: capabilities))
  #expect(state.words[ArmGuestSystemStateLayout.tcr] == 32 | (32 << 16) | (2 << 30))

  var output = [UInt64](repeating: 0xffff, count: ArmGuestSystemStateLayout.wordCount)
  let copied = output.withUnsafeMutableBufferPointer { state.copyWords(into: $0) }
  #expect(copied)
  for index in 0..<ArmGuestSystemStateLayout.wordCount {
    #expect(output[index] == state.words[index])
  }

  var short = [UInt64](repeating: 0xffff, count: ArmGuestSystemStateLayout.wordCount - 1)
  let copiedShort = short.withUnsafeMutableBufferPointer { state.copyWords(into: $0) }
  #expect(!copiedShort)
  #expect(short.allSatisfy { $0 == 0xffff })
}

@Test func translationControlValidationUsesMachineShape() {
  let capabilities = systemCapabilities()
  let tg1_16 = UInt64(1) << 30
  var tcr = UInt64(16) | (UInt64(16) << 16) | (UInt64(5) << 32) | tg1_16
  #expect(armGuestTCRValid(tcr, capabilities: capabilities))

  // IPS encoding six describes 52 output bits and does not fit a 48-bit guest.
  tcr = 16 | (16 << 16) | (6 << 32) | tg1_16
  #expect(!armGuestTCRValid(tcr, capabilities: capabilities))
  #expect(armGuestTCRValid(tcr, capabilities: systemCapabilities(physicalBits: 52)))

  // Encoding seven is reserved, input sizes cannot exceed 48 without LPA2,
  // and the two unallocated granule encodings are malformed. TG1 encoding
  // three is allocated 64 KiB state rather than a reserved encoding.
  tcr = 16 | (16 << 16) | (7 << 32) | tg1_16
  #expect(!armGuestTCRValid(tcr, capabilities: capabilities))
  tcr = 12 | (16 << 16) | (5 << 32) | tg1_16
  #expect(!armGuestTCRValid(tcr, capabilities: capabilities))
  tcr = 16 | (16 << 16) | (5 << 32) | tg1_16 | (3 << 14)
  #expect(!armGuestTCRValid(tcr, capabilities: capabilities))
  tcr = 16 | (16 << 16) | (5 << 32) | (3 << 30)
  #expect(armGuestTCRValid(tcr, capabilities: capabilities))
  tcr = 16 | (16 << 16) | (5 << 32)
  #expect(!armGuestTCRValid(tcr, capabilities: capabilities))

  // FEAT_LPA2 evidence admits a 52-bit input and makes the DS control
  // reproducible; without the feature neither is machine state.
  let lpa2 = systemCapabilities(
    physicalBits: 52, features: [.lpa2Stage1])
  tcr = 12 | (16 << 16) | (5 << 32) | tg1_16
  #expect(armGuestTCRValid(tcr, capabilities: lpa2))
  tcr |= UInt64(1) << 59
  #expect(armGuestTCRValid(tcr, capabilities: lpa2))
  #expect(!armGuestTCRValid(tcr, capabilities: capabilities))
}

@Test func translationBaseAndASIDValidationAreExact() {
  let capabilities = systemCapabilities(physicalBits: 40, asidBits: 16)
  let tcr = UInt64(24) | (UInt64(24) << 16) | (UInt64(2) << 32)
  #expect(armGuestTTBRValid(1 << 39, tcr: tcr, capabilities: capabilities))
  #expect(!armGuestTTBRValid(1 << 40, tcr: tcr, capabilities: capabilities))

  // Eight-bit ASID form carries no high ASID bits. Selecting sixteen-bit
  // ASIDs is valid on a sixteen-bit machine but not on an eight-bit machine.
  #expect(armGuestTTBRValid(255 << 48, tcr: tcr, capabilities: capabilities))
  #expect(!armGuestTTBRValid(256 << 48, tcr: tcr, capabilities: capabilities))
  let as16 = tcr | (UInt64(1) << 36)
  #expect(armGuestTTBRValid(65_535 << 48, tcr: as16, capabilities: capabilities))
  #expect(!armGuestTTBRValid(
    65_535 << 48,
    tcr: as16,
    capabilities: systemCapabilities(physicalBits: 40, asidBits: 8)))

  // In the LPA2 TTBR format bits 5...2 carry root bits 51...48.
  let lpa2 = systemCapabilities(
    physicalBits: 52, asidBits: 16, features: [.lpa2Stage1])
  let ds = as16 | (UInt64(1) << 59)
  let highRoot = (UInt64(1) << 51) & ((UInt64(1) << 48) - 1)
  let encodedHighRoot = highRoot | (((UInt64(1) << 51) >> 48) << 2)
  #expect(encodedHighRoot != 0)
  #expect(armGuestTTBRValid(encodedHighRoot, tcr: ds, capabilities: lpa2))
}

@Test func accessAndTimerControlValidationUsesFeatureEvidence() {
  let capabilities = systemCapabilities()
  #expect(armGuestCPACRValid(3 << 20, capabilities: capabilities))
  #expect(armGuestCPACRValid(1 << 20, capabilities: capabilities))
  #expect(!armGuestCPACRValid(3 << 16, capabilities: capabilities))
  #expect(!armGuestCPACRValid(3 << 24, capabilities: capabilities))
  #expect(!armGuestCPACRValid(1 << 28, capabilities: capabilities))
  #expect(!armGuestCPACRValid(1 << 29, capabilities: capabilities))
  #expect(!armGuestCPACRValid(1 << 30, capabilities: capabilities))
  #expect(!armGuestCPACRValid(1 << 31, capabilities: capabilities))
  #expect(armGuestCPACRValid(
    (3 << 20) | (3 << 16),
    capabilities: systemCapabilities(features: [.sve2])))
  #expect(armGuestCPACRValid(
    (3 << 20) | (3 << 24),
    capabilities: systemCapabilities(features: [.sme2])))
  #expect(armGuestCPACRValid(
    (3 << 20) | (1 << 28),
    capabilities: systemCapabilities(features: [.mte2])))
  #expect(armGuestCPACRValid(
    (3 << 20) | (1 << 29),
    capabilities: systemCapabilities(features: [.stage1PermissionOverlay])))
  #expect(armGuestCPACRValid(
    (3 << 20) | (1 << 30),
    capabilities: systemCapabilities(features: [.activityMonitors])))

  #expect(armGuestTimerControlValid(0))
  #expect(armGuestTimerControlValid(7))
  #expect(!armGuestTimerControlValid(8))
}

@Test func wholeImageValidationIsAllOrNothingAtAdmission() {
  let capabilities = systemCapabilities()
  var words = systemWords()
  #expect(ArmGuestSystemState.valid(words, capabilities: capabilities))

  words[ArmGuestSystemStateLayout.cntkctl] = 1 << 10
  #expect(!ArmGuestSystemState.valid(words, capabilities: capabilities))
  words[ArmGuestSystemStateLayout.cntkctl] = 0x3ff
  #expect(ArmGuestSystemState.valid(words, capabilities: capabilities))

  words[ArmGuestSystemStateLayout.cntvCtl] = 8
  #expect(!ArmGuestSystemState.valid(words, capabilities: capabilities))
  words[ArmGuestSystemStateLayout.cntvCtl] = 7
  #expect(ArmGuestSystemState.valid(words, capabilities: capabilities))

  words[ArmGuestSystemStateLayout.cpacr] = 1 << 29
  #expect(!ArmGuestSystemState.valid(words, capabilities: capabilities))
  words[ArmGuestSystemStateLayout.cpacr] = 3 << 20
  #expect(ArmGuestSystemState.valid(words, capabilities: capabilities))

  #expect(ArmGuestSystemState(words: words, capabilities: capabilities) != nil)
  words[ArmGuestSystemStateLayout.ttbr0] = 256 << 48
  #expect(ArmGuestSystemState(words: words, capabilities: capabilities) == nil)
}
