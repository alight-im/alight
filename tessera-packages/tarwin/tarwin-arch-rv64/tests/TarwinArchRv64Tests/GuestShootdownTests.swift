import Testing
import TarwinArchRv64

@Test func guestShootdownPageUsesTheShiftedX4Operand() {
  let request = Rv64GuestShootdown(
    .page(guestPhysical: 0x20_4000, vmid: 19), mode: .sv48x4)
  #expect(request.map(rv64GuestLocalInvalidation)?.rs1 == (0x20_4000 >> 2))
}

@Test func guestShootdownWholeVMIDKeepsOnlyTheVMIDOperand() {
  let request = Rv64GuestShootdown(.guestAddressSpace(vmid: 19), mode: .sv48x4)
  #expect(
    request.map(rv64GuestLocalInvalidation)?.wholeGuestAddressSpace == true
      && request.map(rv64GuestLocalInvalidation)?.rs1 == 0
      && request.map(rv64GuestLocalInvalidation)?.rs2 == 19)
}

@Test func guestShootdownOperandsMatchTheArchitecturalEncoding() {
  guard let request = Rv64GuestShootdown(
    .page(guestPhysical: 0x8000_0000, vmid: 7), mode: .sv48x4),
    let operands = rvHfenceGvmaOperands(gpa: 0x8000_0000, vmid: 7, mode: .sv48x4)
  else {
    Issue.record("valid guest shootdown or operands refused")
    return
  }
  let local = rv64GuestLocalInvalidation(request)
  #expect(local.rs1 == operands.rs1 && local.rs2 == operands.rs2)
}

@Test func guestShootdownRejectsBareZeroAndMisalignedRequests() {
  let page = Rv64GuestLiveEditInvalidation.page(guestPhysical: 0x2000, vmid: 1)
  #expect(
    Rv64GuestShootdown(page, mode: .bare) == nil
      && Rv64GuestShootdown(
        .page(guestPhysical: 0, vmid: 1), mode: .sv48x4) == nil
      && Rv64GuestShootdown(
        .page(guestPhysical: 0x2001, vmid: 1), mode: .sv48x4) == nil
      && Rv64GuestShootdown(
        .guestAddressSpace(vmid: 0), mode: .sv48x4) == nil)
}

@Test func guestShootdownWidthIsTheSelectedX4Mode() {
  let beyondSv48 = UInt64(1) << 50
  let valid = Rv64GuestShootdown(
    .page(guestPhysical: beyondSv48, vmid: 3), mode: .sv57x4) != nil
    && Rv64GuestShootdown(
      .page(guestPhysical: beyondSv48, vmid: 3), mode: .sv48x4) == nil
  #expect(valid)
}

@Test func guestLiveEditRefusesAmbiguousVMIDZero() {
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 4096, levelFromLeaf: 0, replaced: .leaf,
      mode: .sv48x4, vmid: 0) == nil)
}

@Test func guestShootdownValidationStaysFlatAcrossArchitecturalPopulation() {
  var checksum: UInt64 = 0
  for ordinal in 0..<16_383 {
    let vmid = UInt16(ordinal + 1)
    let request = Rv64GuestShootdown(
      .page(guestPhysical: 0x4000, vmid: vmid), mode: .sv48x4)
    if let local = request.map(rv64GuestLocalInvalidation) {
      checksum &+= local.rs2
    }
  }
  #expect(checksum == UInt64(16_383 * 16_384 / 2))
}

@Test func guestShootdownRecordStartsPendingAndResetNeverFabricatesEvidence() {
  guard let request = Rv64GuestShootdown(.guestAddressSpace(vmid: 19), mode: .sv48x4) else {
    Issue.record("valid guest shootdown refused")
    return
  }
  let record = Rv64GuestShootdownRecord(request)
  #expect(record.outcome() == .pending)
  record.reset()
  #expect(record.outcome() == .pending)
  #expect(record.shootdown == request)
}
