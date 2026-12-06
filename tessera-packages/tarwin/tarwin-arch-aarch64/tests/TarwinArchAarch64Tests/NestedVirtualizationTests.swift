import Testing
@testable import TarwinArchAarch64

private func trapESR(iss: UInt32) -> UInt64 {
  (UInt64(0x18) << 26) | (UInt64(1) << 25) | UInt64(iss)
}

@Test func systemRegisterEncodingComposesExactISSFieldOrder() {
  let encoding = ArmSystemRegisterEncoding(op0: 3, op1: 4, crn: 2, crm: 1, op2: 0)
  #expect(encoding?.issSystemFields == ((UInt32(3) << 20) | (UInt32(4) << 14) | (UInt32(2) << 10) | (UInt32(1) << 1)))
}

@Test func systemRegisterEncodingRejectsImpossibleArchitecturalFields() {
  #expect(
    ArmSystemRegisterEncoding(op0: 1, op1: 0, crn: 0, crm: 0, op2: 0) == nil
      && ArmSystemRegisterEncoding(op0: 3, op1: 8, crn: 0, crm: 0, op2: 0) == nil
      && ArmSystemRegisterEncoding(op0: 3, op1: 0, crn: 16, crm: 0, op2: 0) == nil
      && ArmSystemRegisterEncoding(op0: 3, op1: 0, crn: 0, crm: 16, op2: 0) == nil
      && ArmSystemRegisterEncoding(op0: 3, op1: 0, crn: 0, crm: 0, op2: 8) == nil)
}

@Test func systemRegisterTrapDecodesExactRegisterDirectionAndTarget() {
  let encoding = ArmVNCRRegister.vttbrEL2.systemRegister
  let iss = encoding.issSystemFields | UInt32(19) << 5 | 1
  let trap = ArmSystemRegisterTrap(exceptionSyndrome: trapESR(iss: iss))
  #expect(
    trap?.encoding == encoding && trap?.targetRegister == 19 && trap?.direction == .read)
}

@Test func systemRegisterTrapRejectsMalformedSyndromeAuthority() {
  let encoding = ArmVNCRRegister.vttbrEL2.systemRegister
  let validISS = encoding.issSystemFields | UInt32(19) << 5
  let wrongClass = trapESR(iss: validISS) & ~(UInt64(0x3f) << 26)
  let shortInstruction = trapESR(iss: validISS) & ~(UInt64(1) << 25)
  let reservedISS = trapESR(iss: validISS | 1 << 22)
  let nonzeroISS2 = trapESR(iss: validISS) | UInt64(1) << 32
  let nonzeroTop = trapESR(iss: validISS) | UInt64(1) << 63
  #expect(
    ArmSystemRegisterTrap(exceptionSyndrome: wrongClass) == nil
      && ArmSystemRegisterTrap(exceptionSyndrome: shortInstruction) == nil
      && ArmSystemRegisterTrap(exceptionSyndrome: reservedISS) == nil
      && ArmSystemRegisterTrap(exceptionSyndrome: nonzeroISS2) == nil
      && ArmSystemRegisterTrap(exceptionSyndrome: nonzeroTop) == nil)
}

@Test func nestedHCRCompositionRequiresMachineNV2AndAdmittedOuterControl() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let guest = ArmNestedVirtualizationHCR.nv
  #expect(
    ArmNestedVirtualizationHCR.outerControlWrite(
      hostControl: host, guestControl: guest, machineWideFeatures: []) == nil
      && ArmNestedVirtualizationHCR.outerControlWrite(
        hostControl: ArmGuestHypervisorControl.rw, guestControl: guest,
        machineWideFeatures: [.nv2]) == nil)
}

@Test func nestedHCROuterCompositionForcesNV2WithoutRewritingGuestNV1() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let guest = ArmNestedVirtualizationHCR.nv | ArmNestedVirtualizationHCR.at
    | ArmNestedVirtualizationHCR.nv1
  let control = ArmNestedVirtualizationHCR.outerControlWrite(
    hostControl: host, guestControl: guest, machineWideFeatures: [.nv2])
  #expect(
    control != nil
      && control! & ArmNestedVirtualizationHCR.nv != 0
      && control! & ArmNestedVirtualizationHCR.nv2 != 0
      && control! & ArmNestedVirtualizationHCR.nv1 != 0
      && ArmNestedVirtualizationHCR.memoryBackedMechanismEnabled(in: control!))
}

@Test func nestedHCROuterCompositionPreservesNV2FamilyBitsWhenNVIsClear() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let guest = ArmNestedVirtualizationHCR.nv1 | ArmNestedVirtualizationHCR.at
    | ArmNestedVirtualizationHCR.nv2
  let control = ArmNestedVirtualizationHCR.outerControlWrite(
    hostControl: host, guestControl: guest, machineWideFeatures: [.nv2])
  #expect(
    control != nil
      && control! & ArmNestedVirtualizationHCR.nv == 0
      && control! & ArmNestedVirtualizationHCR.nv1 != 0
      && control! & ArmNestedVirtualizationHCR.at != 0
      && control! & ArmNestedVirtualizationHCR.nv2 != 0)
}

@Test func nestedHCROuterCompositionDropsInactiveDelayedTrapConfiguration() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let delayed = ArmNestedVirtualizationHCR.twedEnable | ArmNestedVirtualizationHCR.twedDelayMask
  let inactive = ArmNestedVirtualizationHCR.outerControlWrite(
    hostControl: host, guestControl: delayed, machineWideFeatures: [.nv2])
  let active = ArmNestedVirtualizationHCR.outerControlWrite(
    hostControl: host, guestControl: delayed | ArmNestedVirtualizationHCR.twe,
    machineWideFeatures: [.nv2])
  #expect(
    inactive != nil && inactive! & delayed == 0
      && active != nil && active! & delayed == delayed)
}

@Test func nestedHCRNeverLetsGuestControlHostOnlyAuthority() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let guest = ArmNestedVirtualizationHCR.nv | ArmGuestHypervisorControl.e2h
    | ArmGuestHypervisorControl.tge | ArmNestedVirtualizationHCR.api | ArmNestedVirtualizationHCR.apk
    | ArmNestedVirtualizationHCR.fien
  let control = ArmNestedVirtualizationHCR.outerControlWrite(
    hostControl: host, guestControl: guest, machineWideFeatures: [.nv2])
  #expect(
    control != nil
      && control! & ArmGuestHypervisorControl.tge == 0
      && control! & ArmNestedVirtualizationHCR.api == 0
      && control! & ArmNestedVirtualizationHCR.apk == 0
      && control! & ArmNestedVirtualizationHCR.fien == 0
      && control! & ArmNestedVirtualizationHCR.nv1 == 0)
}

@Test func nestedHCRVirtualNV2ModeRequiresExactExecutionForm() {
  let base = ArmGuestHypervisorControl.e2h | ArmNestedVirtualizationHCR.nv
    | ArmNestedVirtualizationHCR.nv2
  #expect(
    ArmNestedVirtualizationHCR.virtualHypervisorUsesMemoryBackedNV2(base)
      && !ArmNestedVirtualizationHCR.virtualHypervisorUsesMemoryBackedNV2(
        base | ArmNestedVirtualizationHCR.nv1)
      && !ArmNestedVirtualizationHCR.virtualHypervisorUsesMemoryBackedNV2(
        base | ArmGuestHypervisorControl.tge)
      && !ArmNestedVirtualizationHCR.virtualHypervisorUsesMemoryBackedNV2(
        base & ~ArmGuestHypervisorControl.e2h)
      && !ArmNestedVirtualizationHCR.virtualHypervisorUsesMemoryBackedNV2(
        base & ~ArmNestedVirtualizationHCR.nv2))
}

@Test func nestedHCRCompositionRejectsArchitecturallyReservedBits() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let reserved38 = UInt64(1) << 38
  let reserved39 = UInt64(1) << 39
  #expect(
    ArmNestedVirtualizationHCR.outerControlWrite(
      hostControl: host | reserved38, guestControl: 0, machineWideFeatures: [.nv2]) == nil
      && ArmNestedVirtualizationHCR.outerControlWrite(
        hostControl: host, guestControl: reserved39, machineWideFeatures: [.nv2]) == nil
      && ArmNestedVirtualizationHCR.hypervisorContextControlWrite(
        hostControl: host, sanitizedGuestControl: reserved38, machineWideFeatures: [.nv2]) == nil)
}

@Test func nestedHCRHypervisorContextArmsMandatoryHostMechanisms() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let control = ArmNestedVirtualizationHCR.hypervisorContextControlWrite(
    hostControl: host, sanitizedGuestControl: 0, machineWideFeatures: [.nv2])
  #expect(
    control != nil
      && control! & ArmNestedVirtualizationHCR.nv != 0
      && control! & ArmNestedVirtualizationHCR.nv2 != 0
      && control! & ArmNestedVirtualizationHCR.at != 0
      && control! & ArmNestedVirtualizationHCR.ttlb != 0
      && control! & ArmNestedVirtualizationHCR.nv1 != 0)
}

@Test func nestedHCRHypervisorContextLeavesNV1ClearForVirtualE2H() {
  let host = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw
  let control = ArmNestedVirtualizationHCR.hypervisorContextControlWrite(
    hostControl: host, sanitizedGuestControl: ArmGuestHypervisorControl.e2h,
    machineWideFeatures: [.nv2])
  #expect(control != nil && control! & ArmNestedVirtualizationHCR.nv1 == 0)
}

@Test func nestedExceptionReturnDecodesOnlyArchitecturalTrapShape() {
  let base = (UInt64(0x1a) << 26) | (UInt64(1) << 25)
  #expect(
    ArmNestedExceptionReturn(exceptionSyndrome: base | 2) == .eret
      && ArmNestedExceptionReturn(exceptionSyndrome: base | 1) == .eretax
      && ArmNestedExceptionReturn(exceptionSyndrome: base) == nil
      && ArmNestedExceptionReturn(exceptionSyndrome: base | 3) == nil
      && ArmNestedExceptionReturn(exceptionSyndrome: base | 4) == nil)
}

@Test func vncrTableRoundTripsEveryRegisterWithoutAliasingOrHolesInWords() {
  var uniqueOffsets = Set<UInt16>()
  var uniqueKeys = Set<UInt32>()
  var roundTripped = true
  var count = 0
  for register in ArmVNCRRegister.allCases {
    count += 1
    uniqueOffsets.insert(register.rawValue)
    uniqueKeys.insert(register.systemRegister.key)
    roundTripped = roundTripped
      && ArmVNCRRegister(systemRegister: register.systemRegister) == register
      && register.rawValue % 8 == 0 && register.rawValue < 4096
  }
  #expect(
    count > 0 && uniqueOffsets.count == count && uniqueKeys.count == count && roundTripped)
}

@Test func vncrArchitecturalConstantsMatchReferenceLayout() {
  #expect(
    ArmVNCRRegister.vttbrEL2.rawValue == 0x20
      && ArmVNCRRegister.nvhcrEL2.rawValue == 0x78
      && ArmVNCRRegister.sctlrEL1.rawValue == 0x110
      && ArmVNCRRegister.ttbr0EL1.rawValue == 0x200
      && ArmVNCRRegister.elrEL1.rawValue == 0x230
      && ArmVNCRRegister.ichLR15EL2.rawValue == 0x478
      && ArmVNCRRegister.vsesrEL2.rawValue == 0x508
      && ArmVNCRRegister.ichHFGWTREL2.rawValue == 0xb20)
}

@Test func vncrEncodingConstantsMatchArchitecturalSystemRegisterSelectors() {
  let vttbr = ArmVNCRRegister.vttbrEL2.systemRegister
  let sctlr = ArmVNCRRegister.sctlrEL1.systemRegister
  let ich15 = ArmVNCRRegister.ichLR15EL2.systemRegister
  #expect(
    (vttbr.op0, vttbr.op1, vttbr.crn, vttbr.crm, vttbr.op2) == (3, 4, 2, 1, 0)
      && (sctlr.op0, sctlr.op1, sctlr.crn, sctlr.crm, sctlr.op2) == (3, 0, 1, 0, 0)
      && (ich15.op0, ich15.op1, ich15.crn, ich15.crm, ich15.op2) == (3, 4, 12, 13, 7))
}

@Test func vncrLookupLeavesUnassignedHolesAbsent() {
  let unassigned = ArmSystemRegisterEncoding(op0: 3, op1: 4, crn: 15, crm: 15, op2: 7)
  #expect(
    unassigned != nil && ArmVNCRRegister(systemRegister: unassigned!) == nil
      && ArmVNCRRegister(rawValue: 0x18) == nil
      && ArmVNCRRegister(rawValue: 0x300) == nil
      && ArmVNCRRegister(rawValue: 0xb28) == nil)
}

@Test func vncrWindowValidationIsExactAndFailClosed() {
  #expect(
    ArmVNCRWindow(baseAddress: 0x4000_0000) != nil
      && ArmVNCRWindow(baseAddress: 0) != nil
      && ArmVNCRWindow(baseAddress: 0x4000_0800) != nil
      && ArmVNCRWindow(baseAddress: UInt64.max - 4095) != nil
      && ArmVNCRWindow(baseAddress: UInt64.max - 4094) == nil)
}

@Test func vncrSignExtensionUsesArchitecturalBit48Exactly() {
  #expect(
    ArmVNCRWindow.signExtendedFromBit48(0) == 0
      && ArmVNCRWindow.signExtendedFromBit48(0x0000_8000_0000_0000) == 0x0000_8000_0000_0000
      && ArmVNCRWindow.signExtendedFromBit48(0x0001_0000_0000_0000) == 0xffff_0000_0000_0000
      && ArmVNCRWindow.signExtendedFromBit48(0xffff_8000_0000_0000) == 0xffff_8000_0000_0000)
}

@Test func vncrWindowResolvesOnlyRedirectedSystemRegisterWords() {
  let window = ArmVNCRWindow(baseAddress: 0x4000_0000)
  let redirected = window?.address(forSystemRegister: ArmVNCRRegister.vtcrEL2.systemRegister)
  let unassigned = ArmSystemRegisterEncoding(op0: 3, op1: 4, crn: 15, crm: 15, op2: 7)
  #expect(
    redirected == 0x4000_0040
      && unassigned != nil && window?.address(forSystemRegister: unassigned!) == nil)
}

@Test func vncrDenseSlotsRoundTripOnlyArchitecturalWords() {
  var valid = true
  for register in ArmVNCRRegister.allCases {
    let slot = ArmVNCRWindow.controlSlot(forRegister: register)
    valid = valid && ArmVNCRWindow.register(forControlSlot: slot) == register
  }
  #expect(
    valid && ArmVNCRWindow.register(forControlSlot: 0x18 / 8) == nil
      && ArmVNCRWindow.register(forControlSlot: 512) == nil)
}
