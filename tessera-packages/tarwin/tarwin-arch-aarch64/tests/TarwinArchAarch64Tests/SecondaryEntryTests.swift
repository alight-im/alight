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
      keysPhysical: 0x4003_0000))

  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0000))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0010, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0000))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0,
      keysPhysical: 0x4003_0000))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0008,
      keysPhysical: 0x4003_0000))
  // A missing or misaligned machine-wide key block is not a valid handoff:
  // the CPU would run kernel code before its §6.7 keys exist, or install
  // words the assembly cannot read as aligned pairs.
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0004))
  #expect(
    !ArmSecondaryEntryLayout.validate(
      handoffPhysical: 0x4000_0000, stackTopPhysical: 0x4002_0000,
      keysPhysical: 0x4003_0000, reserved1: 1))
}
