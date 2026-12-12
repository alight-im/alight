import Testing
@testable import TarwinArchAarch64

private func vgicCapabilities(
  listRegisters: UInt8 = 8,
  priorities: UInt8 = 7,
  preemptions: UInt8 = 6,
  identifiers: UInt8 = 16,
  tds: Bool = true,
  nv4: Bool = false,
  extra: UInt64 = 0
) -> ArmVirtualGICCapabilities? {
  let idEncoding: UInt64
  switch identifiers {
  case 16: idEncoding = 0
  case 24: idEncoding = 1
  case 32: idEncoding = 2
  default: return nil
  }
  var raw = UInt64(priorities - 1) << 29
  raw |= UInt64(preemptions - 1) << 26
  raw |= idEncoding << 23
  raw |= 1 << 22 | 1 << 21
  if nv4 { raw |= 1 << 20 }
  if tds { raw |= 1 << 19 }
  raw |= UInt64(listRegisters - 1) | extra
  return ArmVirtualGICCapabilities(rawValue: raw)
}

private func control() -> ArmVirtualGICVMControl {
  ArmVirtualGICVMControl(
    priorityMask: 0xf0,
    binaryPoint0: 2,
    binaryPoint1: 3,
    endOfInterruptMode: true,
    commonBinaryPoint: false,
    virtualFIQEnable: false,
    virtualAcknowledgeControl: false,
    group1Enabled: true,
    group0Enabled: true)
}

@Test func virtualGICCapabilitiesDecodeExactWidthsAndRejectReservedEvidence() {
  let capabilities = vgicCapabilities()
  #expect(capabilities != nil)
  #expect(capabilities?.listRegisterCount == 8)
  #expect(capabilities?.priorityBitCount == 7)
  #expect(capabilities?.preemptionBitCount == 6)
  #expect(capabilities?.interruptIDBitCount == 16)
  #expect(capabilities?.activePriorityRegisterCount == 2)
  #expect(capabilities?.minimumBinaryPoint == 2)
  #expect(capabilities?.implementedPriorityMask == 0xfe)
  #expect(capabilities?.priorityIsCanonical(0x40) == true)
  #expect(capabilities?.priorityIsCanonical(0x41) == false)
  #expect(capabilities?.interruptIDFitsWidth(0xffff) == true)
  #expect(capabilities?.interruptIDFitsWidth(0x1_0000) == false)
  #expect(capabilities?.gicv4VirtualInterface == true)
  #expect(capabilities?.supportsGroupTransitionMaintenance == true)

  // Bits eighteen and five are reserved architectural evidence in the
  // baseline register, not private hypervisor feature space.
  #expect(vgicCapabilities(extra: 1 << 18) == nil)
  #expect(vgicCapabilities(extra: 1 << 5) == nil)
  #expect(vgicCapabilities(extra: 1 << 32) == nil)
  #expect(vgicCapabilities(listRegisters: 17) == nil)
  #expect(vgicCapabilities(priorities: 3) == nil)
  #expect(vgicCapabilities(priorities: 5, preemptions: 6) == nil)
  #expect(vgicCapabilities(preemptions: 4) == nil)
  #expect(vgicCapabilities(identifiers: 20) == nil)
}

@Test func virtualGICCapabilityIntersectionPublishesOnlyCommonMachineEvidence() throws {
  let wide = try #require(vgicCapabilities(listRegisters: 12, priorities: 8, preemptions: 7, identifiers: 32))
  let narrow = try #require(
    vgicCapabilities(listRegisters: 4, priorities: 5, preemptions: 5, identifiers: 16, tds: false))
  let intersection = try #require(wide.intersected(with: narrow))
  #expect(intersection.listRegisterCount == 4)
  #expect(intersection.priorityBitCount == 5)
  #expect(intersection.preemptionBitCount == 5)
  #expect(intersection.interruptIDBitCount == 16)
  #expect(intersection.activePriorityRegisterCount == 1)
  #expect(!intersection.supportsGroupTransitionMaintenance)
  #expect(ArmVirtualGICCapabilities(rawValue: intersection.rawValue) == intersection)

  // nV4 is negative-polarity machine evidence: one CPU without the virtual
  // v4 interface makes the machine-wide intersection non-v4 even when the
  // other CPU has the bit clear.
  let v4 = try #require(vgicCapabilities(nv4: false))
  let noV4 = try #require(vgicCapabilities(nv4: true))
  #expect(v4.gicv4VirtualInterface)
  #expect(!noV4.gicv4VirtualInterface)
  #expect(v4.intersected(with: noV4)?.gicv4VirtualInterface == false)
  #expect(noV4.intersected(with: v4)?.gicv4VirtualInterface == false)
  #expect(v4.intersected(with: v4)?.gicv4VirtualInterface == true)
}

@Test func virtualMachineControlUsesArchitecturalBinaryPointWriteSemantics() throws {
  let capabilities = try #require(vgicCapabilities())
  let vmcr = control()
  #expect(vmcr.priorityMask == 0xf0)
  #expect(vmcr.binaryPoint0 == 2)
  #expect(vmcr.binaryPoint1 == 3)
  #expect(vmcr.group0Enabled)
  #expect(vmcr.group1Enabled)
  #expect(vmcr.endOfInterruptMode)

  #expect(vmcr.replacingBinaryPoint(group1: true, guestValue: 0, capabilities: capabilities).binaryPoint1 == 2)
  #expect(vmcr.replacingBinaryPoint(group1: false, guestValue: 0, capabilities: capabilities).binaryPoint0 == 1)
  #expect(vmcr.replacingBinaryPoint(group1: true, guestValue: 6, capabilities: capabilities).binaryPoint1 == 6)
  #expect(vmcr.replacingGroupEnable(group1: true, enabled: false).group1Enabled == false)
  #expect(vmcr.replacingGroupEnable(group1: false, enabled: false).group0Enabled == false)
  #expect(vmcr.replacingPriorityMask(0x80).priorityMask == 0x80)

  var common = ArmVirtualGICVMControl(
    priorityMask: 0xff, binaryPoint0: 6, binaryPoint1: 0, endOfInterruptMode: false,
    commonBinaryPoint: true, virtualFIQEnable: false, virtualAcknowledgeControl: false,
    group1Enabled: true, group0Enabled: false)
  #expect(common.effectiveBinaryPoint1 == 7)
  common = ArmVirtualGICVMControl(
    priorityMask: 0xff, binaryPoint0: 7, binaryPoint1: 0, endOfInterruptMode: false,
    commonBinaryPoint: true, virtualFIQEnable: false, virtualAcknowledgeControl: false,
    group1Enabled: true, group0Enabled: false)
  #expect(common.effectiveBinaryPoint1 == 7)

  // A VEOIM-set value emitted by the constructor decodes back exactly; bit
  // nine is architectural control, not reserved evidence. Bits five and the
  // upper machine lane remain malformed.
  #expect(ArmVirtualGICVMControl(rawValue: vmcr.rawValue) == vmcr)
  #expect(ArmVirtualGICVMControl(rawValue: 1 << 5) == nil)
  #expect(ArmVirtualGICVMControl(rawValue: 1 << 32) == nil)
}

@Test func hypervisorControlSeparatesMachineEOICountFromWriteableControl() throws {
  let writeable = ArmVirtualGICHypervisorControl.enabled
    | ArmVirtualGICHypervisorControl.underflowInterruptEnable
    | ArmVirtualGICHypervisorControl.group1EnableInterruptEnable
  let machine = ArmVirtualGICHypervisorControl(controlWriteValue: writeable, eoiCount: 7)
  #expect(machine.isEnabled)
  #expect(machine.eoiCount == 7)
  #expect(machine.controlWriteValue == writeable)
  #expect(machine.replacingControlBits(ArmVirtualGICHypervisorControl.enabled).eoiCount == 7)
  #expect(machine.replacingControlBits(ArmVirtualGICHypervisorControl.enabled).controlWriteValue
    == ArmVirtualGICHypervisorControl.enabled)

  #expect(ArmVirtualGICHypervisorControl(rawValue: machine.rawValue) == machine)
  #expect(ArmVirtualGICHypervisorControl(rawValue: 1 << 8) == nil)
  #expect(ArmVirtualGICHypervisorControl(rawValue: 1 << 9) == nil)
  #expect(ArmVirtualGICHypervisorControl(rawValue: 1 << 15) == nil)
  #expect(ArmVirtualGICHypervisorControl(rawValue: 1 << 16) == nil)

  let capabilities = try #require(vgicCapabilities())
  #expect(armVirtualGICHypervisorControlAdmitted(
    controlWriteValue: writeable, capabilities: capabilities))
  let noTDS = try #require(vgicCapabilities(tds: false))
  #expect(!armVirtualGICHypervisorControlAdmitted(
    controlWriteValue: writeable, capabilities: noTDS))
  #expect(!armVirtualGICHypervisorControlAdmitted(
    controlWriteValue: 1 << 8, capabilities: capabilities))
  #expect(!armVirtualGICHypervisorControlAdmitted(
    controlWriteValue: 1 << 15, capabilities: capabilities))

  #expect(ArmVirtualGICMaintenanceStatus(registerValue: 0x81) == [.endOfInterrupt, .group1Disabled])
  #expect(ArmVirtualGICMaintenanceStatus(registerValue: 1 << 8) == nil)
}

@Test func listRegisterEncodingIsExactAndFailClosed() throws {
  let software = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 42, priority: 0x80, group1: true, state: .pending,
      endOfInterruptMaintenance: true))
  #expect(software.rawValue & (1 << 62) != 0)
  #expect(software.rawValue & (1 << 63) == 0)
  #expect(software.group1)
  #expect(!software.hardwareBacked)
  #expect(software.endOfInterruptMaintenance)
  #expect(software.virtualInterruptID == 42)
  #expect(software.priority == 0x80)
  #expect(software.physicalInterruptID == nil)
  #expect(ArmVirtualGICListRegister(rawValue: software.rawValue) == software)

  let hardware = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 8192, priority: 0x40, group1: false, state: .pendingActive,
      hardwareBackedPhysicalID: 33))
  #expect(hardware.hardwareBacked)
  #expect(hardware.physicalInterruptID == 33)
  #expect(hardware.state == .pendingActive)
  #expect(!hardware.group1)

  // Bit 41 belongs to the ten-bit physical-ID field when HW is set and is not
  // confused with the software-state EOI bit.
  let physicalWithBit41 = hardware.rawValue | (1 << 41)
  let decodedPhysical = try #require(ArmVirtualGICListRegister(rawValue: physicalWithBit41))
  #expect(decodedPhysical.physicalInterruptID! == 33 | 512)

  #expect(ArmVirtualGICListRegister(rawValue: 1 << 59) == nil)
  #expect(ArmVirtualGICListRegister(rawValue: 1 << 42) == nil)
  #expect(ArmVirtualGICListRegister(rawValue: UInt64(1) << 62 | 1023) == nil)
  #expect(ArmVirtualGICListRegister(rawValue: software.rawValue | 1 << 32) == nil)
  #expect(ArmVirtualGICListRegister(
    virtualInterruptID: 1023, priority: 0, group1: false, state: .pending) == nil)
  #expect(ArmVirtualGICListRegister(
    virtualInterruptID: 42, priority: 0, group1: false, state: .invalid) == nil)
  #expect(ArmVirtualGICListRegister(
    virtualInterruptID: 42, priority: 0, group1: false, state: .pending,
    hardwareBackedPhysicalID: 1020) == nil)

  #expect(hardware.replacingState(.active).state == .active)
  let invalidHardware = hardware.replacingState(.invalid)
  #expect(invalidHardware.state == .invalid)
  #expect(invalidHardware.virtualInterruptID == hardware.virtualInterruptID)
  #expect(!invalidHardware.signalsEndOfInterruptMaintenance)

  // Parity with the architectural maintenance encoding: an invalid
  // software-backed register with EOI set is evidence to fold, not malformed
  // empty space and not a live interrupt identity.
  let invalidSoftware = software.replacingState(.invalid)
  #expect(invalidSoftware.state == .invalid)
  #expect(invalidSoftware.virtualInterruptID == 42)
  #expect(invalidSoftware.endOfInterruptMaintenance)
  #expect(invalidSoftware.signalsEndOfInterruptMaintenance)
  #expect(ArmVirtualGICListRegister(rawValue: invalidSoftware.rawValue) == invalidSoftware)
}

@Test func listRegisterBankPreservesIndicesAndCanonicalMachineShape() throws {
  let capabilities = try #require(vgicCapabilities(listRegisters: 4))
  var bank = ArmVirtualGICListRegisterBank(capabilities: capabilities)
  #expect(bank.emptyStatus == 0xf)

  let first = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 42, priority: 0x80, group1: true, state: .pending))
  let second = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 8192, priority: 0x40, group1: true, state: .active))
  #expect(bank.installFirstEmpty(first) == 0)
  #expect(bank.installFirstEmpty(second) == 1)
  #expect(bank.emptyStatus == 0xc)
  #expect(bank.rawRegister(0) == first.rawValue)
  #expect(bank.rawRegister(1) == second.rawValue)
  #expect(bank.rawRegister(3) == 0)
  #expect(bank.rawRegister(16) == nil)
  let writeBeyondImplementedRejected = bank.write(4, first)
  #expect(!writeBeyondImplementedRejected)
  let firstSlotCleared = bank.write(0, nil)
  #expect(firstSlotCleared)
  #expect(bank.emptyStatus == 0xd)
  #expect(bank.installFirstEmpty(first) == 0)
  #expect(bank.contains(virtualInterruptID: 42))
  #expect(bank.activeIndex(virtualInterruptID: 8192) == 1)

  var raws: [UInt64] = Array(repeating: 0, count: 16)
  raws[0] = first.rawValue
  raws[1] = second.rawValue
  let folded = raws.withUnsafeBufferPointer { pointer in
    ArmVirtualGICListRegisterBank(capabilities: capabilities, rawRegisters: pointer)
  }
  #expect(folded == bank)
  #expect(raws.withUnsafeBufferPointer { bank.foldRawMachineBank($0) })
  #expect(ArmVirtualGICListRegisterBank(capabilities: capabilities) { raws[$0] } == bank)

  var foreign = raws
  foreign[4] = first.rawValue
  #expect(foreign.withUnsafeBufferPointer {
    ArmVirtualGICListRegisterBank(capabilities: capabilities, rawRegisters: $0)
  } == nil)
  var malformed = raws
  malformed[0] |= 1 << 59
  let original = bank
  #expect(!malformed.withUnsafeBufferPointer { bank.foldRawMachineBank($0) })
  #expect(bank == original)

  let wideIdentifier = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 0x1_0000, priority: 0x80, group1: true, state: .pending))
  let wideIdentifierRejected = bank.write(0, wideIdentifier)
  #expect(!wideIdentifierRejected)
  let lowPriorityBits = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 43, priority: 0x81, group1: true, state: .pending))
  let lowPriorityBitsRejected = bank.write(0, lowPriorityBits)
  #expect(!lowPriorityBitsRejected)
}

@Test func acknowledgeMatchesReferencePriorityArithmeticAndUpdatesStateAtomically() throws {
  let capabilities = try #require(vgicCapabilities(preemptions: 6))
  var bank = ArmVirtualGICListRegisterBank(capabilities: capabilities)
  var active = ArmVirtualGICActivePriorities(capabilities: capabilities)
  let vmcr = control()

  // Reference arithmetic mirrored from the architectural pseudocode used by
  // KVM: a group-one priority is preemption-masked by its effective BPR.
  func referencePreemption(_ priority: UInt8, bpr: UInt8) -> UInt8 {
    priority & (UInt8(0xff) << bpr)
  }
  let priorities: [UInt8] = [0x00, 0x18, 0x40, 0x7f, 0x80, 0xf8]
  for priority in priorities {
    #expect(armVirtualGICPreemptionPriority(priority: priority, group1: true, vmcr: vmcr)
      == referencePreemption(priority, bpr: 3))
    #expect(armVirtualGICPreemptionPriority(priority: priority, group1: false, vmcr: vmcr)
      == referencePreemption(priority, bpr: 3))
  }

  let high = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 44, priority: 0x40, group1: true, state: .pending))
  let low = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 45, priority: 0x80, group1: true, state: .pending))
  let inactiveGroup0 = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 46, priority: 0x20, group1: false, state: .pending))
  #expect(bank.installFirstEmpty(low) == 0)
  #expect(bank.installFirstEmpty(high) == 1)
  #expect(bank.installFirstEmpty(inactiveGroup0) == 2)

  let outcome = armVirtualGICAcknowledge(
    group1: true, vmcr: vmcr, listRegisters: &bank, activePriorities: &active)
  #expect(outcome == .acknowledged(virtualInterruptID: 44, listRegister: 1, priority: 0x40))
  #expect(bank.register(1)?.state == .active)
  #expect(active.highestActivePriority == 0x40)

  // The active running priority now masks an equal-or-lower preemption level,
  // even though a lower-priority interrupt remains pending.
  #expect(armVirtualGICAcknowledge(
    group1: true, vmcr: vmcr, listRegisters: &bank, activePriorities: &active) == .spurious)
  #expect(bank.register(0)?.state == .pending)

  // The priority mask excludes visible but numerically too-low work.
  let maskedVMCR = vmcr.replacingPriorityMask(0x20)
  #expect(armVirtualGICAcknowledge(
    group1: true, vmcr: maskedVMCR, listRegisters: &bank, activePriorities: &active) == .spurious)

  // Priority drop follows lowest active-priority bit order independent of the
  // EOIR identity; ownership of deactivation remains composition policy.
  #expect(active.dropHighestActivePriority() == 0x40)
  #expect(active.isIdle)
  #expect(active.dropHighestActivePriority() == 0xff)
}

@Test func endOfInterruptAndSeparateDeactivationMatchArchitecturalOrdering() throws {
  let capabilities = try #require(vgicCapabilities(preemptions: 6))
  var bank = ArmVirtualGICListRegisterBank(capabilities: capabilities)
  var active = ArmVirtualGICActivePriorities(capabilities: capabilities)
  let vmcr = control()
  let interrupt = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 50, priority: 0x40, group1: true, state: .pending,
      endOfInterruptMaintenance: true))
  #expect(bank.installFirstEmpty(interrupt) == 0)
  #expect(armVirtualGICAcknowledge(
    group1: true, vmcr: vmcr, listRegisters: &bank, activePriorities: &active)
    == .acknowledged(virtualInterruptID: 50, listRegister: 0, priority: 0x40))

  // EOIR first drops priority even though separate-deactivation mode leaves
  // the active bit unchanged for a non-LPI.
  #expect(armVirtualGICEndOfInterrupt(
    group1: true, virtualInterruptID: 50, vmcr: vmcr, listRegisters: &bank,
    activePriorities: &active) == .priorityDropOnly(droppedPriority: 0x40, listRegister: 0))
  #expect(active.isIdle)
  #expect(bank.register(0)?.state == .active)

  // DIR then performs only deactivation. The invalid LR retains EOI and the
  // virtual identity as maintenance evidence rather than becoming a zeroed
  // unrelated register.
  #expect(armVirtualGICDeactivate(
    virtualInterruptID: 50, vmcr: vmcr, listRegisters: &bank)
    == .deactivated(listRegister: 0, physicalInterruptID: nil))
  #expect(bank.register(0)?.state == .invalid)
  #expect(bank.register(0)?.signalsEndOfInterruptMaintenance == true)
  // ELRSR does not call this slot empty until the hypervisor consumes the
  // software EOI-maintenance evidence; installation must not overwrite it.
  #expect(bank.emptyStatus & 1 == 0)
  #expect(bank.endOfInterruptStatus == 1)
  let maintenanceControl = ArmVirtualGICHypervisorControl(
    controlWriteValue: ArmVirtualGICHypervisorControl.enabled
      | ArmVirtualGICHypervisorControl.underflowInterruptEnable
      | ArmVirtualGICHypervisorControl.noPendingInterruptEnable)
  #expect(bank.maintenanceStatus(control: maintenanceControl, vmcr: vmcr)
    == [.endOfInterrupt, .underflow, .noPending])

  // Parity with the architectural maintenance scan: the no-pending
  // condition looks for the Pending encoding itself, not the distinct
  // Pending-and-active encoding.
  var pendingActiveBank = ArmVirtualGICListRegisterBank(capabilities: capabilities)
  let pendingActive = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 53, priority: 0x40, group1: true, state: .pendingActive))
  #expect(pendingActiveBank.installFirstEmpty(pendingActive) == 0)
  #expect(pendingActiveBank.maintenanceStatus(control: maintenanceControl, vmcr: vmcr)
    .contains(.noPending))

  #expect(bank.installFirstEmpty(interrupt) == 1)
  let maintenanceSlotCleared = bank.write(0, nil)
  #expect(maintenanceSlotCleared)
  #expect(bank.emptyStatus & 1 == 1)
  #expect(bank.installFirstEmpty(interrupt) == 0)

  // In combined mode EOIR performs deactivation immediately after dropping
  // priority, and exposes the physical DIR obligation carried by HW state.
  let combinedVMCR = ArmVirtualGICVMControl(
    priorityMask: 0xf0, binaryPoint0: 2, binaryPoint1: 3, endOfInterruptMode: false,
    commonBinaryPoint: false, virtualFIQEnable: false, virtualAcknowledgeControl: false,
    group1Enabled: true, group0Enabled: true)
  var hardwareBank = ArmVirtualGICListRegisterBank(capabilities: capabilities)
  var hardwareActive = ArmVirtualGICActivePriorities(capabilities: capabilities)
  let backed = try #require(
    ArmVirtualGICListRegister(
      virtualInterruptID: 51, priority: 0x40, group1: true, state: .pending,
      hardwareBackedPhysicalID: 75))
  #expect(hardwareBank.installFirstEmpty(backed) == 0)
  #expect(armVirtualGICAcknowledge(
    group1: true, vmcr: combinedVMCR, listRegisters: &hardwareBank,
    activePriorities: &hardwareActive)
    == .acknowledged(virtualInterruptID: 51, listRegister: 0, priority: 0x40))
  #expect(armVirtualGICEndOfInterrupt(
    group1: true, virtualInterruptID: 51, vmcr: combinedVMCR,
    listRegisters: &hardwareBank, activePriorities: &hardwareActive)
    == .deactivated(droppedPriority: 0x40, listRegister: 0, physicalInterruptID: 75))
  #expect(hardwareBank.register(0)?.state == .invalid)

  // A wrong identifier still drops priority. Missing non-LPI evidence is an
  // EOIcount event, while missing LPI evidence is not reconstructed through
  // the list registers.
  #expect(hardwareBank.installFirstEmpty(backed) == 0)
  #expect(armVirtualGICAcknowledge(
    group1: true, vmcr: combinedVMCR, listRegisters: &hardwareBank,
    activePriorities: &hardwareActive)
    == .acknowledged(virtualInterruptID: 51, listRegister: 0, priority: 0x40))
  #expect(armVirtualGICEndOfInterrupt(
    group1: true, virtualInterruptID: 52, vmcr: combinedVMCR,
    listRegisters: &hardwareBank, activePriorities: &hardwareActive)
    == .noActiveInterrupt(droppedPriority: 0x40, incrementsEOICount: true))
  #expect(hardwareBank.register(0)?.state == .active)
  #expect(armVirtualGICEndOfInterrupt(
    group1: true, virtualInterruptID: 8192, vmcr: combinedVMCR,
    listRegisters: &hardwareBank, activePriorities: &hardwareActive)
    == .noActiveInterrupt(droppedPriority: 0xff, incrementsEOICount: false))

  // Special identifiers are ignored before the architectural priority drop,
  // so the active-priority bank remains unchanged.
  #expect(active.dropHighestActivePriority() == 0xff)
  let combinedActivation = active.activate(priority: 0x40, group1: true, vmcr: combinedVMCR)
  #expect(combinedActivation)
  #expect(armVirtualGICEndOfInterrupt(
    group1: true, virtualInterruptID: 1023, vmcr: combinedVMCR,
    listRegisters: &hardwareBank, activePriorities: &active) == .ignored)
  #expect(active.highestActivePriority == 0x40)

  // In split mode missing non-LPI deactivation evidence belongs to the
  // later DIR write, so EOIR does not itself request an EOIcount increment.
  #expect(armVirtualGICEndOfInterrupt(
    group1: true, virtualInterruptID: 52, vmcr: vmcr,
    listRegisters: &hardwareBank, activePriorities: &active)
    == .noActiveInterrupt(droppedPriority: 0x40, incrementsEOICount: false))
}

@Test func activePriorityBankRejectsForeignMachineShapeAndDropsInPriorityOrder() throws {
  let capabilities = try #require(vgicCapabilities(preemptions: 5))
  var active = ArmVirtualGICActivePriorities(capabilities: capabilities)
  #expect(active.isIdle)
  let activation80 = active.activate(priority: 0x80, group1: true, vmcr: control())
  #expect(activation80)
  let activation40 = active.activate(priority: 0x40, group1: false, vmcr: control())
  #expect(activation40)
  #expect(active.highestActivePriority == 0x40)
  #expect(active.dropHighestActivePriority() == 0x40)
  #expect(active.highestActivePriority == 0x80)
  #expect(active.dropHighestActivePriority() == 0x80)
  #expect(active.isIdle)

  // An exact priority tie across the two groups clears group zero first,
  // matching the architectural active-priority scan order.
  var tied = ArmVirtualGICActivePriorities(capabilities: capabilities)
  let tiedGroup1Activation = tied.activate(priority: 0x40, group1: true, vmcr: control())
  #expect(tiedGroup1Activation)
  let tiedGroup0Activation = tied.activate(priority: 0x40, group1: false, vmcr: control())
  #expect(tiedGroup0Activation)
  #expect(tied.dropHighestActivePriority() == 0x40)
  #expect(tied.words(group1: false).0 == 0)
  #expect(tied.words(group1: true).0 != 0)

  var group0: [UInt32] = [0, 0, 0, 0]
  var group1: [UInt32] = [1, 0, 0, 0]
  #expect(group0.withUnsafeBufferPointer { zero in
    group1.withUnsafeBufferPointer { one in
      ArmVirtualGICActivePriorities(
        capabilities: capabilities, group0Words: zero, group1Words: one) != nil
    }
  })
  group0[1] = 1
  #expect(group0.withUnsafeBufferPointer { zero in
    group1.withUnsafeBufferPointer { one in
      ArmVirtualGICActivePriorities(
        capabilities: capabilities, group0Words: zero, group1Words: one) == nil
    }
  })

  // The allocation-free indexed machine decoder validates the full system
  // register lane instead of truncating foreign high bits into canonical state.
  #expect(ArmVirtualGICActivePriorities(
    capabilities: capabilities,
    readGroup0: { _ in 0 }, readGroup1: { index in index == 0 ? 1 : 0 }) != nil)
  #expect(ArmVirtualGICActivePriorities(
    capabilities: capabilities,
    readGroup0: { _ in 1 << 32 }, readGroup1: { _ in 0 }) == nil)

  // Parity with the architectural per-word scan order: the implemented AP
  // register index is the outer ordering dimension, with the two groups
  // compared inside that word.
  let twoWordCapabilities = try #require(vgicCapabilities(preemptions: 6))
  var parityGroup0: [UInt32] = [0, 1 << 5, 0, 0]
  var parityGroup1: [UInt32] = [1 << 1, 0, 0, 0]
  var parity = try #require(parityGroup0.withUnsafeBufferPointer { zero in
    parityGroup1.withUnsafeBufferPointer { one in
      ArmVirtualGICActivePriorities(
        capabilities: twoWordCapabilities, group0Words: zero, group1Words: one)
    }
  })
  #expect(parity.dropHighestActivePriority() == UInt8(1 << 2))
  #expect(parity.dropHighestActivePriority() == UInt8((32 + 5) << 2))
}

@Test func virtualGICBankAndAcknowledgeRunAtScaleWithFixedArchitecturalCost() throws {
  let capabilities = try #require(vgicCapabilities(listRegisters: 16))
  var checksum: UInt64 = 0
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    for iteration in 0..<100_000 {
      var bank = ArmVirtualGICListRegisterBank(capabilities: capabilities)
      var active = ArmVirtualGICActivePriorities(capabilities: capabilities)
      let identifier = UInt32(32 + (iteration % 900))
      guard let register = ArmVirtualGICListRegister(
        virtualInterruptID: identifier, priority: UInt8(truncatingIfNeeded: iteration) & 0xf8,
        group1: iteration & 1 == 0, state: .pending), bank.installFirstEmpty(register) != nil
      else { continue }
      let outcome = armVirtualGICAcknowledge(
        group1: iteration & 1 == 0, vmcr: control(), listRegisters: &bank,
        activePriorities: &active)
      switch outcome {
      case .acknowledged(let acknowledged, let index, let priority):
        checksum &+= UInt64(acknowledged) ^ UInt64(index) << 16 ^ UInt64(priority) << 32
      case .spurious:
        checksum &+= 1
      }
    }
  }
  #expect(checksum != 0)
  print("aarch64 virtual GICv3 CPU interface: 100000 install/acknowledge rounds in \(elapsed)")
}
