import TarwinArchAarch64
import Testing

@Test func gicPrioritySpaceCanonicalizesOnlyImplementedHighBits() {
  guard let four = ArmGICPrioritySpace(implementedBits: 4) else {
    Issue.record("four-bit priority space rejected")
    return
  }
  #expect(four.canonicalMask == 0xf0)
  #expect(four.step == 0x10)
  #expect(four.maximumCanonicalValue == 0xf0)
  #expect(four.canonicalPriority(0x30) == 0x30)
  #expect(four.canonicalPriority(0x31) == nil)
  #expect(four.masks(priority: 0xa0, priorityMask: 0x30))
  #expect(!four.masks(priority: 0x20, priorityMask: 0x30))

  guard let eight = ArmGICPrioritySpace(implementedBits: 8) else {
    Issue.record("eight-bit priority space rejected")
    return
  }
  #expect(eight.canonicalMask == 0xff)
  #expect(eight.step == 1)
  #expect(eight.canonicalPriority(0x31) == 0x31)
  #expect(ArmGICPrioritySpace(implementedBits: 3) == nil)
  #expect(ArmGICPrioritySpace(implementedBits: 9) == nil)

  // ICC_CTLR_EL1 bits [10:8] encode implemented priority bits minus one.
  #expect(ArmGICPrioritySpace(controlRegister: UInt64(0) << 8) == nil)
  #expect(ArmGICPrioritySpace(controlRegister: UInt64(2) << 8) == nil)
  #expect(ArmGICPrioritySpace(controlRegister: UInt64(3) << 8)?.implementedBits == 4)
  #expect(ArmGICPrioritySpace(controlRegister: UInt64(5) << 8)?.implementedBits == 6)
  #expect(ArmGICPrioritySpace(controlRegister: UInt64(7) << 8)?.implementedBits == 8)
}

@Test func group1ActivePriorityRegisterCountFollowsImplementedPriorityWidth() {
  #expect(armGICGroup1ActivePriorityRegisterCount(implementedBits: 3) == nil)
  #expect(armGICGroup1ActivePriorityRegisterCount(implementedBits: 4) == 1)
  #expect(armGICGroup1ActivePriorityRegisterCount(implementedBits: 5) == 1)
  #expect(armGICGroup1ActivePriorityRegisterCount(implementedBits: 6) == 2)
  #expect(armGICGroup1ActivePriorityRegisterCount(implementedBits: 7) == 4)
  #expect(armGICGroup1ActivePriorityRegisterCount(implementedBits: 8) == 4)
  #expect(armGICGroup1ActivePriorityRegisterCount(implementedBits: 9) == nil)
}

@Test func tarwinPseudoNMIPolicyKeepsWatchdogAndProfilingAboveOrdinaryMask() {
  for bits: UInt8 in [4, 5, 8] {
    guard let space = ArmGICPrioritySpace(implementedBits: bits),
      let policy = armGICTarwinPseudoNMIPolicy(space: space)
    else {
      Issue.record("priority space or Tarwin policy rejected")
      continue
    }
    #expect(policy.watchdogPriority == 0x10)
    #expect(policy.profilingPriority == 0x20)
    #expect(policy.ordinaryPriority == 0xa0)
    #expect(policy.maskOrdinaryInterruptsPMR == 0x30)
    #expect(policy.watchdogSurvivesOrdinaryMask(in: space))
    #expect(policy.profilingSurvivesOrdinaryMask(in: space))
    #expect(policy.ordinaryIsMasked(in: space))
    #expect(policy.ordinaryIsEnabled(in: space))
    #expect(policy.priorityMaskMaskingOrdinaryInterrupts(currentPMR: 0xf0) == 0x30)
    #expect(policy.priorityMaskMaskingOrdinaryInterrupts(currentPMR: 0x30) == 0x30)
    #expect(policy.priorityMaskMaskingOrdinaryInterrupts(currentPMR: 0x10) == 0x10)
  }
}

@Test func pseudoNMIPolicyRejectsWrongOrderOrNoncanonicalBytes() {
  guard let space = ArmGICPrioritySpace(implementedBits: 4) else {
    Issue.record("four-bit priority space rejected")
    return
  }
  #expect(
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0x11, profilingPriority: 0x20,
      ordinaryPriority: 0xa0, maskOrdinaryInterruptsPMR: 0x30,
      interruptsOnPMR: 0xf0) == nil)
  #expect(
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0xa0, profilingPriority: 0x20,
      ordinaryPriority: 0xa0, maskOrdinaryInterruptsPMR: 0x30,
      interruptsOnPMR: 0xf0) == nil)
  #expect(
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0x10, profilingPriority: 0x20,
      ordinaryPriority: 0x20, maskOrdinaryInterruptsPMR: 0x30,
      interruptsOnPMR: 0xf0) == nil)
  #expect(
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0x10, profilingPriority: 0x20,
      ordinaryPriority: 0xa0, maskOrdinaryInterruptsPMR: 0x10,
      interruptsOnPMR: 0xf0) == nil)
}
