import Foundation
import TarwinArchRv64
import Testing

private func runAdmissionMachine(
  sv48x4: Bool = true
) -> Rv64HypervisorExecutionCapabilities {
  guard let capabilities = Rv64HypervisorExecutionCapabilities(
    physicalAddressBits: 44, vmidBits: 7, guestExternalInterrupts: 16,
    sv39x4: true, sv48x4: sv48x4, sv57x4: false, svadu: true)
  else { preconditionFailure("test hypervisor capabilities malformed") }
  return capabilities
}

private func runAdmissionSystemCapabilities(
  guestPhysicalBits: UInt8 = 44,
  counterOverflowDelegated: Bool = false
) -> Rv64GuestSystemCapabilities {
  guard let capabilities = Rv64GuestSystemCapabilities(
    guestPhysicalBits: guestPhysicalBits, asidBits: 9, sv57: true,
    counterOverflowDelegated: counterOverflowDelegated)
  else { preconditionFailure("test guest-system capabilities malformed") }
  return capabilities
}

private func runAdmissionAllocator() -> Rv64VMIDAllocator {
  guard var allocator = Rv64VMIDAllocator(vmidBits: 7) else {
    preconditionFailure("test VMID allocator malformed")
  }
  while let vmid = allocator.allocate() {
    if vmid == 3 { return allocator }
  }
  preconditionFailure("test VMID must allocate")
}

private func runAdmissionControl(
  machine: Rv64HypervisorExecutionCapabilities,
  hgatp: UInt64? = nil
) -> Rv64HypervisorControlState {
  var words = InlineArray<14, UInt64>(repeating: 0)
  words[Rv64HypervisorControlLayout.hstatus] = Rv64HStatus.vsxl64 | Rv64HStatus.spv
  words[Rv64HypervisorControlLayout.hideleg] = UInt64(1) << 2 | UInt64(1) << 6 | UInt64(1) << 10
  words[Rv64HypervisorControlLayout.henvcfg] = Rv64HEnvironmentConfiguration.stce
  words[Rv64HypervisorControlLayout.hgatp] = hgatp ?? rv64HGATPValue(
    mode: .sv48x4, rootPhysical: 0x8000_0000, vmid: 3, capabilities: machine)!
  words[Rv64HypervisorControlLayout.htimedelta] = UInt64(bitPattern: -4096)
  guard let control = Rv64HypervisorControlState(words: words, capabilities: machine) else {
    preconditionFailure("test control state malformed")
  }
  return control
}

private func runAdmissionSystem(
  capabilities: Rv64GuestSystemCapabilities,
  htimedelta: UInt64 = UInt64(bitPattern: -4096)
) -> Rv64GuestSystemState {
  var words = Rv64GuestSystemState().words
  words[Rv64GuestSystemStateLayout.htimedelta] = htimedelta
  guard let system = Rv64GuestSystemState(words: words, capabilities: capabilities) else {
    preconditionFailure("test system state malformed")
  }
  return system
}

private func runAdmission(
  control: Rv64HypervisorControlState? = nil,
  system: Rv64GuestSystemState? = nil,
  hypervisorCapabilities: Rv64HypervisorExecutionCapabilities? = nil,
  systemCapabilities: Rv64GuestSystemCapabilities? = nil,
  allocator: Rv64VMIDAllocator? = nil
) -> Rv64GuestRunAdmission? {
  let machine = hypervisorCapabilities ?? runAdmissionMachine()
  let systemShape = systemCapabilities ?? runAdmissionSystemCapabilities()
  return Rv64GuestRunAdmission(
    control: control ?? runAdmissionControl(machine: machine),
    system: system ?? runAdmissionSystem(capabilities: systemShape),
    hypervisorCapabilities: machine,
    systemCapabilities: systemShape,
    allocator: allocator ?? runAdmissionAllocator())
}

@Test func guestRunAdmissionBindsTranslationOwnershipAndTimerState() {
  guard let admission = runAdmission() else {
    Issue.record("valid guest run admission refused")
    return
  }
  #expect(admission.mode == .sv48x4 && admission.vmid == 3)
}

@Test func guestRunAdmissionRejectsTimerOwnershipAndDelegationMismatch() {
  let systemShape = runAdmissionSystemCapabilities()
  let wrongTime = runAdmissionSystem(capabilities: systemShape, htimedelta: 0)
  #expect(runAdmission(system: wrongTime) == nil)

  let delegatedShape = runAdmissionSystemCapabilities(counterOverflowDelegated: true)
  #expect(runAdmission(systemCapabilities: delegatedShape) == nil)

  var allocator = runAdmissionAllocator()
  _ = allocator.beginRetirement(of: 3, cachedHarts: Rv64HartBitmap())
  #expect(runAdmission(allocator: allocator) == nil)
  let unowned = runAdmission(allocator: Rv64VMIDAllocator(vmidBits: 7)!)
  #expect(unowned == nil)
}

@Test func guestRunAdmissionRejectsBareAndWidthMachineMismatch() {
  let machine = runAdmissionMachine()
  let bare = runAdmissionControl(machine: machine, hgatp: 0)
  #expect(runAdmission(control: bare) == nil)

  let wide = runAdmissionSystemCapabilities(guestPhysicalBits: 56)
  #expect(runAdmission(systemCapabilities: wide) == nil)

  let noSv48 = runAdmissionMachine(sv48x4: false)
  let mismatchedControl = runAdmissionControl(machine: machine)
  #expect(runAdmission(control: mismatchedControl, hypervisorCapabilities: noSv48) == nil)
}

@Test func guestRunAdmissionValidationIsFixedWorkAtScale() {
  let machine = runAdmissionMachine()
  let systemShape = runAdmissionSystemCapabilities()
  let control = runAdmissionControl(machine: machine)
  let system = runAdmissionSystem(capabilities: systemShape)
  let allocator = runAdmissionAllocator()
  let clock = ContinuousClock()
  var accepted = 0
  let elapsed = clock.measure {
    for _ in 0..<10_000 {
      if Rv64GuestRunAdmission(
        control: control, system: system,
        hypervisorCapabilities: machine, systemCapabilities: systemShape,
        allocator: allocator) != nil {
        accepted += 1
      }
    }
  }
  #expect(accepted == 10_000)
  print("rv64 guest run admission: 10000 validations in \(elapsed)")
}
