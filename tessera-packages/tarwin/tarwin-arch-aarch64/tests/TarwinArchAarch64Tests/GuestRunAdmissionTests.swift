import TarwinArchAarch64
import Testing

private func admissionMachine(
  vmid16: Bool = false,
  asid16: Bool = false,
  physicalEncoding: UInt64 = 2,
  hardwareUpdate: UInt64 = 0,
  lpa2Stage2: Bool = false,
  mte2: Bool = false
) throws -> ArmProcessorSetFeatures {
  let fields = [
    (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
    (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1),
    (4, 20, 2), (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1),
    (7, 8, 1), (7, 20, 2), (8, 32, 1),
  ]
  var words = [UInt64](repeating: 0, count: 17)
  words[0] = 8
  words[9] = 62_500_000
  words[6] |= physicalEncoding
  if vmid16 { words[7] |= UInt64(2) << 4 }
  if asid16 { words[6] |= UInt64(2) << 4 }
  if hardwareUpdate != 0 { words[7] |= hardwareUpdate }
  if lpa2Stage2 { words[6] |= UInt64(3) << 32 }
  if mte2 { words[2] |= UInt64(2) << 8 }
  for (row, shift, value) in fields { words[row] |= UInt64(value) << shift }
  let cpu = try #require(words.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  var machine = ArmProcessorSetFeatures()
  machine.insert(cpu)
  return machine
}

private func admissionSystemCapabilities(
  guestPhysicalBits: UInt8 = 40,
  asidBits: UInt8 = 8,
  features: ArmOptionalProcessorFeatures = []
) throws -> ArmGuestSystemCapabilities {
  try #require(
    ArmGuestSystemCapabilities(
      guestPhysicalBits: guestPhysicalBits, asidBits: asidBits, features: features))
}

private func admissionAllocator(vmidBits: UInt8 = 8) -> ArmVMIDAllocator {
  guard var allocator = ArmVMIDAllocator(vmidBits: vmidBits) else {
    preconditionFailure("test VMID allocator malformed")
  }
  var allocated: UInt16?
  while let vmid = allocator.allocate() {
    if vmid == 3 { allocated = vmid; break }
  }
  guard allocated == 3 else { preconditionFailure("test VMID must allocate") }
  return allocator
}

private func admissionControl(
  inputAddressBits: UInt8 = 40,
  outputAddressBits: UInt8 = 40,
  vmidBits: UInt8 = 8,
  format: ArmStage2DescriptorFormat = .bits48,
  hardwareAccessFlag: Bool = false,
  hardwareDirtyState: Bool = false,
  optionalFeatures: ArmOptionalProcessorFeatures = []
) throws -> ArmStage2TranslationControl {
  try #require(
    ArmStage2TranslationControl(
      inputAddressBits: inputAddressBits, outputAddressBits: outputAddressBits,
      vmidBits: vmidBits, format: format,
      hardwareAccessFlag: hardwareAccessFlag, hardwareDirtyState: hardwareDirtyState,
      optionalFeatures: optionalFeatures))
}

private func admissionContext(
  vmid: UInt16 = 3,
  control: ArmStage2TranslationControl? = nil
) throws -> ArmGuestTranslationContext {
  let translationControl = try control ?? admissionControl()
  // 256 KiB satisfies the width-dependent initial-table alignment of every
  // input width in the 16 KiB granule, including the widest concatenated
  // root the stage-two regime can select.
  return try #require(
    ArmGuestTranslationContext(
      control: translationControl, physicalRoot: 0x4_0000, vmid: vmid))
}

private func admissionSystem(
  capabilities: ArmGuestSystemCapabilities
) throws -> ArmGuestSystemState {
  try #require(ArmGuestSystemState(words: ArmGuestSystemState().words, capabilities: capabilities))
}

private func admissionHCR(vm: Bool = true) -> UInt64 {
  ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.rw | (vm ? 1 : 0)
}

private func admissionSPSR() -> UInt64 {
  ArmGuestSavedProgramState.el1h | 0x3c0
}

private func admission(
  context: ArmGuestTranslationContext? = nil,
  system: ArmGuestSystemState? = nil,
  hypervisorControl: UInt64? = nil,
  savedProgramState: UInt64? = nil,
  machine: ArmProcessorSetFeatures? = nil,
  systemCapabilities: ArmGuestSystemCapabilities? = nil,
  allocator: ArmVMIDAllocator? = nil
) throws -> ArmGuestRunAdmission? {
  let machineEvidence = try machine ?? admissionMachine()
  let capabilities = try systemCapabilities ?? admissionSystemCapabilities()
  return ArmGuestRunAdmission(
    context: try context ?? admissionContext(),
    system: try system ?? admissionSystem(capabilities: capabilities),
    hypervisorControl: hypervisorControl ?? admissionHCR(),
    savedProgramState: savedProgramState ?? admissionSPSR(),
    machine: machineEvidence,
    systemCapabilities: capabilities,
    allocator: allocator ?? admissionAllocator())
}

@Test func guestRunAdmissionBindsTranslationOwnershipAndEntryState() throws {
  let admission = try #require(try admission())
  #expect(admission.context.vmid == 3)
  #expect(admission.stageTwoEnabled)
  #expect(admission.inputAddressBits == 40)
}

@Test func guestRunAdmissionRejectsMissingStageTwoEnableAndMalformedEntryState() throws {
  #expect(try admission(hypervisorControl: admissionHCR(vm: false)) == nil)
  // TGE set is the host-regime routing bit the entry never admits.
  #expect(
    try admission(
      hypervisorControl: admissionHCR() | ArmGuestHypervisorControl.tge) == nil)
  // E2H clear is not Tarwin's host regime.
  #expect(
    try admission(
      hypervisorControl: ArmGuestHypervisorControl.rw | 1) == nil)
  // Illegal-exception-return state and AArch32 mode are never admitted.
  #expect(
    try admission(
      savedProgramState: admissionSPSR() | ArmGuestSavedProgramState.illegalState) == nil)
  #expect(try admission(savedProgramState: admissionSPSR() | (1 << 4)) == nil)
  #expect(try admission(savedProgramState: 6) == nil)
}

@Test func guestRunAdmissionRejectsUnownedAndRetiringVMID() throws {
  var allocator = admissionAllocator()
  #expect(try admission(allocator: allocator) != nil)
  _ = allocator.beginRetirement(of: 3, cachedProcessors: ArmProcessorBitmap())
  #expect(try admission(allocator: allocator) == nil)
  // An allocator that never owned identifier three is positive evidence the
  // translation namespace is not live. A sixteen-bit allocator that happens
  // to own the same low number is still the wrong ownership domain for an
  // eight-bit stage-two control.
  guard let fresh = ArmVMIDAllocator(vmidBits: 8) else {
    preconditionFailure("test VMID allocator malformed")
  }
  #expect(try admission(allocator: fresh) == nil)
  #expect(try admission(allocator: admissionAllocator(vmidBits: 16)) == nil)
}

@Test func guestRunAdmissionRejectsWidthMismatch() throws {
  // The virtual machine's exposure wider than the stage-two input width can
  // never translate its whole physical contract.
  let wide = try admissionSystemCapabilities(guestPhysicalBits: 44)
  #expect(try admission(systemCapabilities: wide) == nil)
  let exact = try admissionSystemCapabilities(guestPhysicalBits: 40)
  #expect(try admission(systemCapabilities: exact) != nil)
  // A stage-two output width beyond the machine's narrowest physical width
  // would walk into addresses no CPU can back. The test machine advertises
  // the 40-bit PARange encoding, so a 44-bit output is malformed evidence.
  let wideOutput = try admissionContext(
    control: admissionControl(inputAddressBits: 40, outputAddressBits: 40))
  #expect(try admission(context: wideOutput) != nil)
  let beyondMachine = try admissionContext(
    control: admissionControl(inputAddressBits: 44, outputAddressBits: 44))
  #expect(try admission(context: beyondMachine) == nil)
}

// A control selecting hardware access-flag update cannot enter on a
// machine whose evidence does not include it machine-wide.
@Test func guestRunAdmissionRejectsASIDWidthBeyondMachineEvidence() throws {
  // The test machine implements eight-bit ASIDs. A capabilities contract
  // validating images against sixteen-bit ASIDs would admit state no CPU
  // here can execute.
  let wideASID = try admissionSystemCapabilities(asidBits: 16)
  #expect(try admission(systemCapabilities: wideASID) == nil)
  let wideMachine = try admissionMachine(asid16: true)
  #expect(try admission(machine: wideMachine, systemCapabilities: wideASID) != nil)
}

@Test func guestRunAdmissionRejectsSystemFeatureEvidenceOutsideTheMachineIntersection() throws {
  // The reset image itself happens not to use MTE, but a capabilities
  // contract claiming MTE evidence would validate later images no CPU in
  // this machine can execute. Admission binds the contract, not merely the
  // current bit pattern produced under it.
  let mteCapabilities = try admissionSystemCapabilities(features: [.mte2])
  #expect(try admission(systemCapabilities: mteCapabilities) == nil)
  let mteMachine = try admissionMachine(mte2: true)
  #expect(try admission(machine: mteMachine, systemCapabilities: mteCapabilities) != nil)
}

@Test func guestRunAdmissionRejectsHardwareUpdateWithoutMachineEvidence() throws {
  let accessControl = try admissionContext(
    control: admissionControl(
      hardwareAccessFlag: true, optionalFeatures: [.hardwareAccessFlag]))
  #expect(try admission(context: accessControl) == nil)
  let accessMachine = try admissionMachine(hardwareUpdate: 1)
  #expect(try admission(context: accessControl, machine: accessMachine) != nil)
}

// Sixteen-bit VMIDs in the control need machine-wide FEAT_VMID16 evidence.
@Test func guestRunAdmissionRejectsWideVMIDWithoutMachineEvidence() throws {
  let wideControl = try admissionContext(
    control: admissionControl(vmidBits: 16, optionalFeatures: [.vmid16]))
  #expect(try admission(context: wideControl) == nil)
  let wideMachine = try admissionMachine(vmid16: true)
  guard var wideAllocator = ArmVMIDAllocator(vmidBits: 16) else {
    preconditionFailure("test VMID allocator malformed")
  }
  var owned = false
  while let vmid = wideAllocator.allocate() {
    if vmid == 3 { owned = true; break }
  }
  #expect(owned)
  #expect(
    try admission(context: wideControl, machine: wideMachine, allocator: wideAllocator) != nil)
}

// The 52-bit descriptor regime requires machine-wide stage-two LPA2.
@Test func guestRunAdmissionRejectsLPA2WithoutMachineEvidence() throws {
  let lpa2Control = try admissionContext(
    control: admissionControl(
      inputAddressBits: 48, outputAddressBits: 48, format: .bits52,
      optionalFeatures: [.lpa2Stage2]))
  #expect(try admission(context: lpa2Control) == nil)
  let lpa2Machine = try admissionMachine(physicalEncoding: 5, lpa2Stage2: true)
  #expect(try admission(context: lpa2Control, machine: lpa2Machine) != nil)
}

@Test func guestRunAdmissionRejectsMalformedSystemImage() throws {
  let capabilities = try admissionSystemCapabilities()
  var words = ArmGuestSystemState().words
  // A TCR input size below the architectural 25-bit floor is malformed.
  words[ArmGuestSystemStateLayout.tcr] = 40 | (40 << 16) | (2 << 30)
  #expect(ArmGuestSystemState(words: words, capabilities: capabilities) == nil)
  // Admission re-validates even a legitimately constructed image against the
  // capabilities presented: an image built for a wider machine is not
  // normalized onto a narrower one.
  let wideCapabilities = try admissionSystemCapabilities(guestPhysicalBits: 40)
  let system = try admissionSystem(capabilities: wideCapabilities)
  #expect(try admission(system: system) != nil)
}

@Test func guestRunAdmissionValidationIsFixedWorkAtScale() throws {
  let machineEvidence = try admissionMachine()
  let capabilities = try admissionSystemCapabilities()
  let context = try admissionContext()
  let system = try admissionSystem(capabilities: capabilities)
  let allocator = admissionAllocator()
  var admitted = 0
  for _ in 0..<1_024 {
    if ArmGuestRunAdmission(
      context: context, system: system,
      hypervisorControl: admissionHCR(), savedProgramState: admissionSPSR(),
      machine: machineEvidence, systemCapabilities: capabilities,
      allocator: allocator) != nil
    {
      admitted += 1
    }
  }
  #expect(admitted == 1_024)
}
