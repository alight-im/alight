import Foundation
import Testing
import TarwinArchRv64

private func capabilities(
  physicalAddressBits: UInt8 = 44,
  vmidBits: UInt8 = 7,
  guestExternalInterrupts: UInt8 = 16,
  sv39x4: Bool = true,
  sv48x4: Bool = true,
  sv57x4: Bool = false,
  svadu: Bool = true,
  doubleTrap: Bool = false
) -> Rv64HypervisorExecutionCapabilities {
  guard let capabilities = Rv64HypervisorExecutionCapabilities(
    physicalAddressBits: physicalAddressBits,
    vmidBits: vmidBits,
    guestExternalInterrupts: guestExternalInterrupts,
    sv39x4: sv39x4,
    sv48x4: sv48x4,
    sv57x4: sv57x4,
    svadu: svadu,
    doubleTrap: doubleTrap)
  else { fatalError("test capabilities malformed") }
  return capabilities
}

@Test func hgatpEncodesModeVMIDAndPhysicalRootExactly() {
  let machine = capabilities()
  let root: UInt64 = 0x8abc_0000
  let word = rv64HGATPValue(mode: .sv48x4, rootPhysical: root, vmid: 37, capabilities: machine)
  #expect(word != nil)
  #expect(word! >> 60 == 9)
  #expect((word! >> 44) & 0x3fff == 37)
  #expect((word! & ((UInt64(1) << 44) - 1)) << 12 == root)
  #expect(rv64HGATPValid(word!, capabilities: machine))
}

@Test func hgatpRefusesCapabilityMismatchAndNonzeroBareContext() {
  let machine = capabilities()
  #expect(rv64HGATPValue(mode: .bare, capabilities: machine) == 0)
  #expect(rv64HGATPValue(mode: .bare, rootPhysical: 4096, capabilities: machine) == nil)
  #expect(rv64HGATPValue(mode: .bare, vmid: 1, capabilities: machine) == nil)
  #expect(rv64HGATPValue(mode: .sv48x4, rootPhysical: 16_384, vmid: 0, capabilities: machine) == nil)
  #expect(rv64HGATPValue(mode: .sv39x4, rootPhysical: 16_384, vmid: 1, capabilities: capabilities(sv39x4: false)) == nil)
  #expect(rv64HGATPValue(mode: .sv48x4, rootPhysical: 16_384, vmid: 1, capabilities: capabilities(sv48x4: false)) == nil)
  #expect(rv64HGATPValue(mode: .sv57x4, rootPhysical: 4096, vmid: 1, capabilities: machine) == nil)
  #expect(rv64HGATPValue(mode: .sv57x4, rootPhysical: 16_384, vmid: 1, capabilities: capabilities(sv57x4: true)) != nil)
  #expect(rv64HGATPValue(mode: .sv48x4, rootPhysical: 4096, vmid: 1, capabilities: machine) == nil)
  #expect(rv64HGATPValue(mode: .sv48x4, rootPhysical: 4097, vmid: 1, capabilities: machine) == nil)
  #expect(rv64HGATPValue(mode: .sv48x4, rootPhysical: UInt64(1) << 44, vmid: 1, capabilities: machine) == nil)
  #expect(rv64HGATPValue(mode: .sv48x4, rootPhysical: 16_384, vmid: 128, capabilities: machine) == nil)
}

@Test func hgatpValidationRejectsReservedModesAndAliasing() {
  let machine = capabilities()
  let valid = rv64HGATPValue(mode: .sv39x4, rootPhysical: 0x4000, vmid: 2, capabilities: machine)!
  #expect(rv64HGATPValid(valid, capabilities: machine))
  #expect(!rv64HGATPValid(valid & ~(UInt64(0x3fff) << 44), capabilities: machine))
  #expect(!rv64HGATPValid(UInt64(11) << 60, capabilities: machine))
  #expect(!rv64HGATPValid(valid | UInt64(1) << 58, capabilities: machine))
  #expect(!rv64HGATPValid(valid, capabilities: capabilities(vmidBits: 1)))
  let highRoot = rv64HGATPValue(
    mode: .sv39x4, rootPhysical: UInt64(1) << 40, vmid: 2, capabilities: machine)!
  #expect(rv64HGATPValid(highRoot, capabilities: machine))
  #expect(!rv64HGATPValid(highRoot, capabilities: capabilities(physicalAddressBits: 40)))
}

@Test func hstatusRequiresLittleEndianRV64AndImplementedGEILEN() {
  let machine = capabilities()
  let valid = Rv64HStatus.vsxl64 | Rv64HStatus.spv | UInt64(16) << 12
  #expect(rv64HStatusValid(valid, capabilities: machine))
  #expect(rv64HStatusAdmitsGuestEntry(valid, capabilities: machine))
  #expect(!rv64HStatusValid(valid | Rv64HStatus.vsbe, capabilities: machine))
  #expect(!rv64HStatusValid(valid & ~Rv64HStatus.vsxl64, capabilities: machine))
  #expect(!rv64HStatusValid(valid | 1, capabilities: machine))
  #expect(!rv64HStatusValid(valid & ~(UInt64(16) << 12) | UInt64(17) << 12, capabilities: machine))
  #expect(!rv64HStatusValid(valid | UInt64(1) << 48, capabilities: machine))
  #expect(rv64HStatusValid(valid | UInt64(2) << 48, capabilities: machine))
  #expect(!rv64HStatusAdmitsGuestEntry(valid & ~Rv64HStatus.spv, capabilities: machine))
}

@Test func hstatusKeepsTrapStateBitsAsStateRatherThanReservedControl() {
  let machine = capabilities()
  let runtime = Rv64HStatus.vsxl64 | Rv64HStatus.spv | Rv64HStatus.gva | Rv64HStatus.spvp
    | Rv64HStatus.hu | Rv64HStatus.vtvm | Rv64HStatus.vtw | Rv64HStatus.vtsr
  #expect(rv64HStatusValid(runtime, capabilities: machine))
  #expect(rv64HStatusAdmitsGuestEntry(runtime, capabilities: machine))
}

@Test func exceptionDelegationRejectsHostOwnedAndImpossibleCauses() {
  #expect(rv64HypervisorExceptionDelegationValid(0))
  #expect(rv64HypervisorExceptionDelegationValid(UInt64(1) << 1 | UInt64(1) << 8 | UInt64(1) << 15 | UInt64(1) << 18 | UInt64(1) << 19))
  #expect(!rv64HypervisorExceptionDelegationValid(UInt64(1) << 0))
  #expect(!rv64HypervisorExceptionDelegationValid(UInt64(1) << 9))
  #expect(!rv64HypervisorExceptionDelegationValid(UInt64(1) << 10))
  #expect(!rv64HypervisorExceptionDelegationValid(UInt64(1) << 16))
  #expect(!rv64HypervisorExceptionDelegationValid(UInt64(1) << 20))
  #expect(!rv64HypervisorExceptionDelegationValid(UInt64(1) << 24))
  #expect(!rv64HypervisorExceptionDelegationValid(UInt64(1) << 63))
}

@Test func interruptDelegationIsExactlyThePortableVirtualSupervisorSet() {
  #expect(rv64HypervisorInterruptDelegationValid(0))
  #expect(rv64HypervisorInterruptDelegationValid(UInt64(1) << 2 | UInt64(1) << 6))
  #expect(rv64HypervisorInterruptDelegationValid(UInt64(1) << 10))
  #expect(!rv64HypervisorInterruptDelegationValid(UInt64(1) << 3))
  #expect(!rv64HypervisorInterruptDelegationValid(UInt64(1) << 16))
  #expect(!rv64HypervisorInterruptDelegationValid(UInt64(1) << 13))
  #expect(rv64HypervisorInterruptDelegationValid(
    UInt64(1) << 13, counterOverflowDelegation: true))
  #expect(!rv64HypervisorInterruptDelegationValid(UInt64(1) << 63))
}

@Test func hypervisorInterruptControlKeepsInjectionAndEnableWidthsExact() {
  #expect(rv64HypervisorInterruptEnableValid(0))
  #expect(rv64HypervisorInterruptEnableValid(UInt64(1) << 2 | UInt64(1) << 6 | UInt64(1) << 10 | UInt64(1) << 12))
  #expect(!rv64HypervisorInterruptEnableValid(UInt64(1) << 1))
  #expect(!rv64HypervisorInterruptEnableValid(UInt64(1) << 13))
  #expect(!rv64HypervisorInterruptEnableValid(
    UInt64(1) << 12, guestExternalInterrupts: 0))
  #expect(rv64HypervisorInterruptEnableValid(
    UInt64(1) << 12, guestExternalInterrupts: 1))
  #expect(rv64HypervisorVirtualInterruptPendingValid(0))
  #expect(rv64HypervisorVirtualInterruptPendingValid(UInt64(1) << 2 | UInt64(1) << 6 | UInt64(1) << 10))
  #expect(!rv64HypervisorVirtualInterruptPendingValid(UInt64(1) << 12))
  #expect(!rv64HypervisorVirtualInterruptPendingValid(UInt64(1) << 63))
}

@Test func counterAndGuestExternalEnableWordsUseImplementedWidthExactly() {
  let machine = capabilities(guestExternalInterrupts: 4)
  #expect(rv64HypervisorCounterEnableValid(0xffff_ffff))
  #expect(!rv64HypervisorCounterEnableValid(UInt64(1) << 32))
  #expect(rv64HypervisorGuestExternalEnableValid(0, capabilities: machine))
  #expect(rv64HypervisorGuestExternalEnableValid(0b1111 << 1, capabilities: machine))
  #expect(!rv64HypervisorGuestExternalEnableValid(1, capabilities: machine))
  #expect(!rv64HypervisorGuestExternalEnableValid(1 << 5, capabilities: machine))
  #expect(rv64HypervisorGuestExternalEnableValid(0, capabilities: capabilities(guestExternalInterrupts: 0)))
  #expect(!rv64HypervisorGuestExternalEnableValid(2, capabilities: capabilities(guestExternalInterrupts: 0)))
}

@Test func henvcfgRejectsReservedShapesAndMissingOptionalEvidence() {
  let machine = capabilities()
  let valid = Rv64HEnvironmentConfiguration.lpe | Rv64HEnvironmentConfiguration.sse
    | UInt64(3) << 4 | Rv64HEnvironmentConfiguration.cbcfe
    | Rv64HEnvironmentConfiguration.cbze | UInt64(2) << 32
    | Rv64HEnvironmentConfiguration.adue | Rv64HEnvironmentConfiguration.pbmte
    | Rv64HEnvironmentConfiguration.stce
  #expect(rv64HypervisorEnvironmentValid(valid, capabilities: machine))
  #expect(!rv64HypervisorEnvironmentValid(valid | 2, capabilities: machine))
  let reservedCBIE = valid & ~Rv64HEnvironmentConfiguration.cbieMask | UInt64(2) << 4
  #expect(!rv64HypervisorEnvironmentValid(reservedCBIE, capabilities: machine))
  let reservedPMM = valid & ~Rv64HEnvironmentConfiguration.pmmMask | UInt64(1) << 32
  #expect(!rv64HypervisorEnvironmentValid(reservedPMM, capabilities: machine))
  #expect(!rv64HypervisorEnvironmentValid(valid, capabilities: capabilities(svadu: false)))
  #expect(!rv64HypervisorEnvironmentValid(Rv64HEnvironmentConfiguration.dte, capabilities: machine))
  #expect(rv64HypervisorEnvironmentValid(
    Rv64HEnvironmentConfiguration.dte,
    capabilities: capabilities(doubleTrap: true)))
}


@Test func hypervisorStateEnableValidationUsesTheExactArchitecturalMasks() {
  let rich = Rv64StateEnable0.custom | Rv64StateEnable0.floatingPointCSR
    | Rv64StateEnable0.jumpVectorTable | Rv64StateEnable0.controlTransferRecords
    | Rv64StateEnable0.debugTriggerContext | Rv64StateEnable0.interruptFile
    | Rv64StateEnable0.advancedInterruptArchitecture | Rv64StateEnable0.indirectCSR
    | Rv64StateEnable0.environmentConfiguration | Rv64StateEnable0.stateEnable
  #expect(rv64HypervisorStateEnableValid(rich, index: 0))
  #expect(!rv64HypervisorStateEnableValid(rich | UInt64(1) << 3, index: 0))
  #expect(!rv64HypervisorStateEnableValid(rich | UInt64(1) << 55, index: 0))
  #expect(!rv64HypervisorStateEnableValid(rich | UInt64(1) << 56, index: 0))
  #expect(!rv64HypervisorStateEnableValid(rich | UInt64(1) << 61, index: 0))
  for index: UInt8 in [1, 2, 3] {
    #expect(rv64HypervisorStateEnableValid(0, index: index))
    #expect(rv64HypervisorStateEnableValid(Rv64StateEnable0.stateEnable, index: index))
    #expect(!rv64HypervisorStateEnableValid(Rv64StateEnable0.interruptFile, index: index))
  }
  #expect(!rv64HypervisorStateEnableValid(0, index: 4))
  var tuple = InlineArray<4, UInt64>(repeating: 0)
  tuple[0] = Rv64StateEnable0.advancedInterruptArchitecture | Rv64StateEnable0.interruptFile
  tuple[1] = Rv64StateEnable0.stateEnable
  #expect(rv64HypervisorStateEnablesValid(tuple))
  tuple[2] = UInt64(1)
  #expect(!rv64HypervisorStateEnablesValid(tuple))
}

@Test func supervisorStateEnableResetIsExactlyZeroOnEveryRegister() {
  for index: UInt8 in [0, 1, 2, 3] {
    #expect(rv64SupervisorStateEnableResetValid(0, index: index))
    #expect(!rv64SupervisorStateEnableResetValid(Rv64StateEnable0.custom, index: index))
  }
  #expect(!rv64SupervisorStateEnableResetValid(0, index: 4))
}

private func validControlWords(machine: Rv64HypervisorExecutionCapabilities) -> InlineArray<14, UInt64> {
  var words = InlineArray<14, UInt64>(repeating: 0)
  words[Rv64HypervisorControlLayout.hstatus] = Rv64HStatus.vsxl64 | Rv64HStatus.spv
  words[Rv64HypervisorControlLayout.hedeleg] = UInt64(1) << 1 | UInt64(1) << 8
  words[Rv64HypervisorControlLayout.hideleg] = UInt64(1) << 2 | UInt64(1) << 6 | UInt64(1) << 10
  words[Rv64HypervisorControlLayout.hie] = UInt64(1) << 2 | UInt64(1) << 12
  words[Rv64HypervisorControlLayout.hvip] = UInt64(1) << 10
  words[Rv64HypervisorControlLayout.hcounteren] = 7
  words[Rv64HypervisorControlLayout.henvcfg] = Rv64HEnvironmentConfiguration.lpe
    | Rv64HEnvironmentConfiguration.sse | Rv64HEnvironmentConfiguration.stce
  words[Rv64HypervisorControlLayout.hgeie] = 2
  words[Rv64HypervisorControlLayout.hgatp] = rv64HGATPValue(
    mode: .sv48x4, rootPhysical: 0x8000_0000, vmid: 3, capabilities: machine)!
  words[Rv64HypervisorControlLayout.htimedelta] = UInt64(bitPattern: -4096)
  words[Rv64HypervisorControlLayout.hstateen0] = Rv64StateEnable0.advancedInterruptArchitecture
    | Rv64StateEnable0.interruptFile | Rv64StateEnable0.indirectCSR
    | Rv64StateEnable0.environmentConfiguration
  words[Rv64HypervisorControlLayout.hstateen1] = 0
  words[Rv64HypervisorControlLayout.hstateen2] = 0
  words[Rv64HypervisorControlLayout.hstateen3] = 0
  return words
}

@Test func completeControlStateValidationIsAllOrNothing() {
  let machine = capabilities()
  let words = validControlWords(machine: machine)
  #expect(Rv64HypervisorControlState.valid(words, capabilities: machine))
  guard let state = Rv64HypervisorControlState(words: words, capabilities: machine) else {
    Issue.record("valid control state refused")
    return
  }
  #expect(state.admitsGuestEntry(capabilities: machine))
  for index in 0..<Rv64HypervisorControlLayout.wordCount {
    var damaged = words
    damaged[index] = index == Rv64HypervisorControlLayout.htimedelta ? damaged[index] : ~damaged[index]
    if index != Rv64HypervisorControlLayout.htimedelta {
      #expect(Rv64HypervisorControlState(words: damaged, capabilities: machine) == nil)
    }
  }
  var copied = InlineArray<14, UInt64>(repeating: 0)
  let copiedCount = withUnsafeMutableBytes(of: &copied) { bytes in
    let buffer = UnsafeMutableBufferPointer<UInt64>(
      start: bytes.baseAddress?.assumingMemoryBound(to: UInt64.self), count: Rv64HypervisorControlLayout.wordCount)
    return state.copyWords(into: buffer) ? Rv64HypervisorControlLayout.wordCount : 0
  }
  #expect(copiedCount == Rv64HypervisorControlLayout.wordCount)
  for index in 0..<Rv64HypervisorControlLayout.wordCount {
    #expect(copied[index] == words[index])
  }
}

@Test func controlValidationAndCopyOperationsStayFlatAtScale() {
  let machine = capabilities()
  let words = validControlWords(machine: machine)
  guard let state = Rv64HypervisorControlState(words: words, capabilities: machine) else {
    Issue.record("valid scale state refused")
    return
  }
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for round in 0..<100_000 {
      var copy = InlineArray<14, UInt64>(repeating: 0)
      let written = withUnsafeMutableBytes(of: &copy) { bytes in
        let buffer = UnsafeMutableBufferPointer<UInt64>(
          start: bytes.baseAddress?.assumingMemoryBound(to: UInt64.self), count: Rv64HypervisorControlLayout.wordCount)
        return state.copyWords(into: buffer)
      }
      #expect(written)
      copy[Rv64HypervisorControlLayout.hstatus] ^= UInt64(round & 1) << 6
      if round & 1 == 0 { copy[Rv64HypervisorControlLayout.hstatus] |= Rv64HStatus.gva }
      #expect(Rv64HypervisorControlState.valid(copy, capabilities: machine))
      checksum &+= copy[Rv64HypervisorControlLayout.hgatp]
    }
  }
  #expect(checksum != 0)
  print("rv64 hypervisor control validation and copy: 100000 states in \(elapsed)")
}

/// The control image's byte offsets and the state-enable CSR numbers are one
/// contract with `Entry.S`: a drift there would publish or capture the wrong
/// architectural register even though every hosted validator still passed.
@Test func hypervisorControlAssemblyCarriesStateEnableInTheCanonicalLayout() throws {
  let source = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/TarwinArchRv64Asm/Entry.S")
  let text = try String(contentsOf: source, encoding: .utf8)
  for (offset, csr) in [(80, "0x60c"), (88, "0x60d"), (96, "0x60e"), (104, "0x60f")] {
    #expect(text.contains("ld t0, \(offset)(a0)"))
    #expect(text.contains("csrw \(csr), t0"))
    #expect(text.contains("csrr t0, \(csr)"))
    #expect(text.contains("sd t0, \(offset)(a0)"))
  }
  // Every hart entry initializes and proves sstateen0...3 before user or
  // guest execution can be published.
  #expect(text.contains(".macro TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES"))
  for csr in ["0x10c", "0x10d", "0x10e", "0x10f"] {
    #expect(text.contains("csrw \(csr), zero"))
    #expect(text.contains("csrr t1, \(csr)") || text.contains("csrr t0, \(csr)"))
  }
}
