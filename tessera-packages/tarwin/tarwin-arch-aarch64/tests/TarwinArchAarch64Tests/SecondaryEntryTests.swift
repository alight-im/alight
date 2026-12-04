import TarwinArchAarch64
import Testing

@Test func secondaryEntryLayoutValidationIsExact() {
  #expect(ArmSecondaryEntryLayout.size == 32)
  #expect(ArmSecondaryEntryLayout.alignment == 32)
  #expect(ArmSecondaryEntryLayout.stackTop == 0)
  #expect(ArmSecondaryEntryLayout.context == 8)
  #expect(ArmSecondaryEntryLayout.keys == 16)
  #expect(ArmSecondaryEntryLayout.reserved1 == 24)

  #expect(
    ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0000, format: .bits48))

  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0000, format: .bits48))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0010, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0000, format: .bits48))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0,
      keysPhysical: 0x4003_0000, format: .bits48))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0008,
      keysPhysical: 0x4003_0000, format: .bits48))
  // A missing or misaligned machine-wide key block is not a valid handoff:
  // the CPU would run kernel code before its §6.7 keys exist, or install
  // words the assembly cannot read as aligned pairs.
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0, format: .bits48))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0004, format: .bits48))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0000, reserved1: 1, format: .bits48))
}

@Test func secondaryEntryPinnedAddressesUseTheSelectedPhysicalOutputWidth() {
  func valid(
    handoff: UInt64 = 0x4000_0000, stackTop: UInt64 = 0x4002_0000,
    keys: UInt64 = 0x4003_0000, format: ArmDescriptorFormat
  ) -> Bool {
    ArmSecondaryEntryLayout.validate(
      handoffPhysical: handoff, stackTopPhysical: stackTop,
      keysPhysical: keys, format: format)
  }
  #expect(valid(handoff: 1 << 48, format: .bits52))
  #expect(valid(stackTop: 1 << 48, format: .bits52))
  #expect(valid(keys: 1 << 48, format: .bits52))
  #expect(!valid(handoff: 1 << 48, format: .bits48))
  // A stack top is one-past-end rather than a byte inside the stack, so it
  // may equal the output limit when the backing ends exactly there.
  #expect(valid(stackTop: 1 << 48, format: .bits48))
  #expect(!valid(keys: 1 << 48, format: .bits48))
  #expect(!valid(handoff: 1 << 52, format: .bits52))
  #expect(valid(stackTop: 1 << 52, format: .bits52))
  #expect(!valid(keys: 1 << 52, format: .bits52))
  #expect(!valid(stackTop: (1 << 52) + 16, format: .bits52))
  #expect(valid(keys: (1 << 48) - 80, format: .bits48))
  // Eight-byte alignment alone does not prove the eighty-byte key block's
  // end representable.
  #expect(!valid(keys: (1 << 48) - 8, format: .bits48))
}
