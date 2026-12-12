import Testing

@testable import TarwinArchX64

private typealias L = X64GuestSystemStateLayout

private func admissionCapabilities(
  physicalBits: UInt8 = 44, offerLA57: Bool = true,
  extendedStateComponents: UInt64 = 0xe7
) -> X64GuestSystemCapabilities {
  // Bit twelve is LA57: offerable machine evidence. Whether a machine
  // implements the mode is exactly the cross-state fact admission binds.
  guard let capabilities = X64GuestSystemCapabilities(
    guestPhysicalBits: physicalBits,
    cr4Allowed: 0x36_04f0 | (offerLA57 ? 1 << 12 : 0),
    extendedStateComponents: extendedStateComponents, rdtscp: true)
  else { fatalError("test capabilities must be well formed") }
  return capabilities
}

private func admissionSystem(
  capabilities: X64GuestSystemCapabilities,
  la57: Bool = false
) throws -> X64GuestSystemState {
  var words = X64GuestSystemState().words
  words[L.cr0] = UInt64(1) << 31 | 0x6000_0011
  words[L.cr4] = UInt64(1) << 5 | (la57 ? UInt64(1) << 12 : 0)
  words[L.efer] = 1 | 1 << 8 | 1 << 10 | 1 << 11
  words[L.segmentBase] = 0 | UInt64(0x9b | 1 << 9) << 16 | 0xffff << 32
  return try #require(X64GuestSystemState(words: words, capabilities: capabilities))
}

private func admissionTarget(
  la57: Bool, physical: UInt8 = 46, linear: UInt8 = 57, avx512: Bool = true
) -> X64TargetFeatures {
  var snapshot = [UInt64](repeating: 0, count: 40)
  snapshot[0] = 13
  snapshot[4] = 0x80000008
  snapshot[36] = UInt64(physical) | UInt64(linear) << 8
  let required = [
    (10, [0, 1, 5, 9, 12, 13, 19, 20, 21, 22, 23, 24, 25, 26, 28, 29, 30]),
    (11, [4, 5, 9, 16]),
    (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
    (18, [0, 5]), (23, [8]), (24, [0, 1, 2]),
  ]
  for (row, bits) in required {
    for bit in bits { snapshot[row] |= UInt64(1) << UInt64(bit) }
  }
  if la57 { snapshot[14] |= UInt64(1) << 16 }
  if avx512 {
    snapshot[13] |= UInt64(1) << 16  // AVX-512F
    snapshot[24] |= 0xe0  // opmask, ZMM_Hi256 and Hi16_ZMM XSAVE components
  }
  return snapshot.withUnsafeBufferPointer { X64TargetFeatures($0)! }
}

private func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
  var result: UInt64 = 0
  for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
  return result
}

private func vmxEvidence() -> X64HypervisorEvidence {
  X64HypervisorEvidence(
    vmxCPUID: true,
    pinBasedControls: controlMSR([7]),
    primaryControls: controlMSR([31]),
    secondaryControls: controlMSR([1, 7]),
    eptVpidCapability: (UInt64(1) << 6) | (UInt64(1) << 14),
    svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0)
}

private func svmEvidence(asidCount: UInt32 = 16) -> X64HypervisorEvidence {
  X64HypervisorEvidence(
    vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
    eptVpidCapability: 0, svmCPUID: true,
    svmFeaturesEDX: UInt64(1) | (UInt64(1) << 13),
    svmASIDCount: asidCount)
}

private func vmxMachine(
  la57: Bool = true, linear: UInt8 = 57, avx512: Bool = true
) -> X64ProcessorSetFeatures {
  var machine = X64ProcessorSetFeatures()
  machine.insert(
    X64CPUFeatureEvidence(
      target: admissionTarget(la57: la57, linear: linear, avx512: avx512),
      hypervisor: vmxEvidence()))
  return machine
}

private func svmMachine(
  la57: Bool = true, linear: UInt8 = 57, avx512: Bool = true
) -> X64ProcessorSetFeatures {
  var machine = X64ProcessorSetFeatures()
  machine.insert(
    X64CPUFeatureEvidence(
      target: admissionTarget(la57: la57, linear: linear, avx512: avx512),
      hypervisor: svmEvidence()))
  return machine
}

private func admissionPool() -> (X64VPIDPool, X64VPIDAssignment) {
  guard var pool = X64VPIDPool(limit: 8, processor: 0) else {
    fatalError("vpid pool refused")
  }
  guard case .assigned(let lease) = pool.assign(
    current: 0, currentGeneration: 0, currentOwner: 0)
  else { fatalError("vpid lease refused") }
  return (pool, lease)
}

private func admissionASIDPool() -> (X64SVMASIDPool, X64SVMASIDAssignment) {
  guard var pool = X64SVMASIDPool(count: 16, processor: 0) else {
    fatalError("asid pool refused")
  }
  guard let lease = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) else {
    fatalError("asid lease refused")
  }
  return (pool, lease)
}

private let admissionRoot: UInt64 = 0x1_0000_0000
private let admissionEPTP = admissionRoot | 0x1e

@Test func vmxGuestRunAdmissionBindsRootLeaseAndSystemImage() throws {
  let capabilities = admissionCapabilities()
  let (pool, lease) = admissionPool()
  let admission = try #require(
    X64VMXGuestRunAdmission(
      system: admissionSystem(capabilities: capabilities),
      eptp: admissionEPTP, lease: lease,
      machine: vmxMachine(), systemCapabilities: capabilities,
      pool: pool))
  #expect(admission.eptp == admissionEPTP && admission.lease == lease)
}

@Test func guestRunAdmissionRejectsOfferedZMMStateOutsideMachineEvidence() throws {
  let capabilities = admissionCapabilities()
  let system = try admissionSystem(capabilities: capabilities)
  let (vpidPool, vpidLease) = admissionPool()
  #expect(
    X64VMXGuestRunAdmission(
      system: system, eptp: admissionEPTP, lease: vpidLease,
      machine: vmxMachine(avx512: false), systemCapabilities: capabilities,
      pool: vpidPool) == nil)
  let narrowCapabilities = admissionCapabilities(extendedStateComponents: 7)
  #expect(
    X64VMXGuestRunAdmission(
      system: try admissionSystem(capabilities: narrowCapabilities),
      eptp: admissionEPTP, lease: vpidLease,
      machine: vmxMachine(avx512: false), systemCapabilities: narrowCapabilities,
      pool: vpidPool) != nil)

  let (asidPool, asidLease) = admissionASIDPool()
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: asidLease,
      machine: svmMachine(avx512: false), systemCapabilities: capabilities,
      pool: asidPool) == nil)
}

@Test func vmxGuestRunAdmissionRejectsNonVMXMachineAndBadRoots() throws {
  let capabilities = admissionCapabilities()
  let system = try admissionSystem(capabilities: capabilities)
  let (pool, lease) = admissionPool()
  // A uniform SVM machine never admits VMX execution state.
  #expect(
    X64VMXGuestRunAdmission(
      system: system, eptp: admissionEPTP, lease: lease,
      machine: svmMachine(), systemCapabilities: capabilities, pool: pool) == nil)
  // An unsupported empty machine admits nothing.
  #expect(
    X64VMXGuestRunAdmission(
      system: system, eptp: admissionEPTP, lease: lease,
      machine: X64ProcessorSetFeatures(), systemCapabilities: capabilities, pool: pool) == nil)
  // Root above the machine's narrowest physical width, a foreign memory type
  // and the architectural zero root are malformed publication evidence.
  #expect(
    X64VMXGuestRunAdmission(
      system: system, eptp: UInt64(1) << 46 | 0x1e, lease: lease,
      machine: vmxMachine(), systemCapabilities: capabilities, pool: pool) == nil)
  #expect(
    X64VMXGuestRunAdmission(
      system: system, eptp: admissionRoot, lease: lease,
      machine: vmxMachine(), systemCapabilities: capabilities, pool: pool) == nil)
  #expect(
    X64VMXGuestRunAdmission(
      system: system, eptp: 0x1e, lease: lease,
      machine: vmxMachine(), systemCapabilities: capabilities, pool: pool) == nil)
}

@Test func vmxGuestRunAdmissionRejectsStaleLeaseEvidence() throws {
  let capabilities = admissionCapabilities()
  let system = try admissionSystem(capabilities: capabilities)
  let (pool, lease) = admissionPool()
  // Generation and owner are the freshness proof: a lease of the wrong
  // generation, the wrong owning CPU or another pool's numeric space is not
  // evidence for this entry.
  let oldGeneration = X64VPIDAssignment(vpid: lease.vpid, generation: 0, owner: lease.owner)
  let foreignOwner = X64VPIDAssignment(vpid: lease.vpid, generation: 1, owner: 1)
  let zeroLease = X64VPIDAssignment(vpid: 0, generation: 1, owner: 0)
  let beyondLimit = X64VPIDAssignment(vpid: 8, generation: 1, owner: 0)
  for stale in [oldGeneration, foreignOwner, zeroLease, beyondLimit] {
    #expect(
      X64VMXGuestRunAdmission(
        system: system, eptp: admissionEPTP, lease: stale,
        machine: vmxMachine(), systemCapabilities: capabilities, pool: pool) == nil)
  }
}

@Test func vmxGuestRunAdmissionRejectsWidthAndPagingModeMismatch() throws {
  let capabilities = admissionCapabilities()
  let (pool, lease) = admissionPool()
  // A virtual machine exposing more physical width than the machine
  // implements cannot translate its contract.
  let wideCapabilities = admissionCapabilities(physicalBits: 52)
  let wideSystem = try admissionSystem(capabilities: wideCapabilities)
  #expect(
    X64VMXGuestRunAdmission(
      system: wideSystem, eptp: admissionEPTP, lease: lease,
      machine: vmxMachine(), systemCapabilities: wideCapabilities, pool: pool) == nil)
  // Guest state in the five-level regime never enters a machine without
  // machine-wide LA57, regardless of what the capturing CPU implemented.
  let la57System = try admissionSystem(capabilities: capabilities, la57: true)
  #expect(
    X64VMXGuestRunAdmission(
      system: la57System, eptp: admissionEPTP, lease: lease,
      machine: vmxMachine(la57: true), systemCapabilities: capabilities, pool: pool) != nil)
  #expect(
    X64VMXGuestRunAdmission(
      system: la57System, eptp: admissionEPTP, lease: lease,
      machine: vmxMachine(la57: false), systemCapabilities: capabilities, pool: pool) == nil)
  // LA57 instruction evidence without the machine-wide 57-bit linear width
  // is not execution evidence for the five-level regime either.
  #expect(
    X64VMXGuestRunAdmission(
      system: la57System, eptp: admissionEPTP, lease: lease,
      machine: vmxMachine(la57: true, linear: 48), systemCapabilities: capabilities,
      pool: pool) == nil)
  // Offering LA57 is itself machine-binding evidence even when the stopped
  // image does not currently set the bit: a later image validated under that
  // contract could select the missing regime after migration.
  let inactiveSystem = try admissionSystem(capabilities: capabilities)
  #expect(
    X64VMXGuestRunAdmission(
      system: inactiveSystem, eptp: admissionEPTP, lease: lease,
      machine: vmxMachine(la57: false, linear: 48), systemCapabilities: capabilities,
      pool: pool) == nil)
  let fourLevelCapabilities = admissionCapabilities(offerLA57: false)
  let fourLevelSystem = try admissionSystem(capabilities: fourLevelCapabilities)
  #expect(
    X64VMXGuestRunAdmission(
      system: fourLevelSystem, eptp: admissionEPTP, lease: lease,
      machine: vmxMachine(la57: false, linear: 48),
      systemCapabilities: fourLevelCapabilities, pool: pool) != nil)
}

@Test func svmGuestRunAdmissionRejectsFiveLevelStateOnAFourLevelMachine() throws {
  let capabilities = admissionCapabilities()
  let system = try admissionSystem(capabilities: capabilities, la57: true)
  let (pool, lease) = admissionASIDPool()
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: lease,
      machine: svmMachine(la57: true), systemCapabilities: capabilities, pool: pool) != nil)
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: lease,
      machine: svmMachine(la57: false), systemCapabilities: capabilities, pool: pool) == nil)
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: lease,
      machine: svmMachine(la57: true, linear: 48), systemCapabilities: capabilities,
      pool: pool) == nil)
  let inactiveSystem = try admissionSystem(capabilities: capabilities)
  #expect(
    X64SVMGuestRunAdmission(
      system: inactiveSystem, nestedPagingRoot: admissionRoot, lease: lease,
      machine: svmMachine(la57: false, linear: 48), systemCapabilities: capabilities,
      pool: pool) == nil)
  let fourLevelCapabilities = admissionCapabilities(offerLA57: false)
  #expect(
    X64SVMGuestRunAdmission(
      system: try admissionSystem(capabilities: fourLevelCapabilities),
      nestedPagingRoot: admissionRoot, lease: lease,
      machine: svmMachine(la57: false, linear: 48),
      systemCapabilities: fourLevelCapabilities, pool: pool) != nil)
}

@Test func svmGuestRunAdmissionBindsRootLeaseAndSystemImage() throws {
  let capabilities = admissionCapabilities()
  let (pool, lease) = admissionASIDPool()
  let admission = try #require(
    X64SVMGuestRunAdmission(
      system: admissionSystem(capabilities: capabilities),
      nestedPagingRoot: admissionRoot, lease: lease,
      machine: svmMachine(), systemCapabilities: capabilities,
      pool: pool))
  #expect(admission.nestedPagingRoot == admissionRoot && admission.lease == lease)
}

@Test func svmGuestRunAdmissionRejectsMalformedRootsAndStaleLeases() throws {
  let capabilities = admissionCapabilities()
  let system = try admissionSystem(capabilities: capabilities)
  let (pool, lease) = admissionASIDPool()
  // VMX-only machines never admit SVM execution state.
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: lease,
      machine: vmxMachine(), systemCapabilities: capabilities, pool: pool) == nil)
  // The zero root is the architectural no-translation shape rather than a
  // production nested table; misaligned and out-of-width frames are malformed.
  for badRoot in [UInt64(0), admissionRoot + 1, UInt64(1) << 46] {
    #expect(
      X64SVMGuestRunAdmission(
        system: system, nestedPagingRoot: badRoot, lease: lease,
        machine: svmMachine(), systemCapabilities: capabilities, pool: pool) == nil)
  }
  // The last aligned frame wholly inside the narrowest width is admitted;
  // one frame number higher straddles out of the machine.
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: (UInt64(1) << 46) - 4096, lease: lease,
      machine: svmMachine(), systemCapabilities: capabilities, pool: pool) != nil)

  let foreignOwner = X64SVMASIDAssignment(
    asid: lease.asid, generation: lease.generation, owner: 1, control: .none)
  let oldGeneration = X64SVMASIDAssignment(
    asid: lease.asid, generation: 0, owner: lease.owner, control: .none)
  let zeroASID = X64SVMASIDAssignment(
    asid: 0, generation: lease.generation, owner: lease.owner, control: .none)
  let beyondCount = X64SVMASIDAssignment(
    asid: 16, generation: lease.generation, owner: lease.owner, control: .none)
  for stale in [foreignOwner, oldGeneration, zeroASID, beyondCount] {
    #expect(
      X64SVMGuestRunAdmission(
        system: system, nestedPagingRoot: admissionRoot, lease: stale,
        machine: svmMachine(), systemCapabilities: capabilities, pool: pool) == nil)
  }

  // A pool built for a wider ASID count than this machine implements never
  // enters it, even with a numerically valid lease.
  guard var widePool = X64SVMASIDPool(count: 32, processor: 0) else {
    fatalError("wide asid pool refused")
  }
  guard let wideLease = widePool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else { fatalError("wide asid lease refused") }
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: wideLease,
      machine: svmMachine(), systemCapabilities: capabilities, pool: widePool) == nil)
  // The same pool enters a machine whose count covers it.
  var widerMachine = X64ProcessorSetFeatures()
  widerMachine.insert(
    X64CPUFeatureEvidence(target: admissionTarget(la57: true), hypervisor: svmEvidence(asidCount: 32)))
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: wideLease,
      machine: widerMachine, systemCapabilities: capabilities, pool: widePool) != nil)
}

@Test func svmGuestRunAdmissionAdmitsTheFlushCarryingWrapLease() throws {
  let capabilities = admissionCapabilities()
  let system = try admissionSystem(capabilities: capabilities)
  // Fill a small pool to numeric wrap: the next lease carries the all-ASIDs
  // obligation, which is exactly the evidence the first VMRUN consumes.
  guard var pool = X64SVMASIDPool(count: 2, processor: 0) else {
    fatalError("asid pool refused")
  }
  guard let first = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) else {
    fatalError("first asid lease refused")
  }
  guard let wrapped = pool.assign(
    current: first.asid, currentGeneration: first.generation, currentOwner: 2)
  else { fatalError("wrapped asid lease refused") }
  #expect(wrapped.control == .allASIDs && pool.allASIDsFlushPending)
  #expect(
    X64SVMGuestRunAdmission(
      system: system, nestedPagingRoot: admissionRoot, lease: wrapped,
      machine: svmMachine(), systemCapabilities: capabilities, pool: pool) != nil)
}

@Test func guestRunAdmissionValidationIsFixedWorkAtScale() throws {
  let capabilities = admissionCapabilities()
  let system = try admissionSystem(capabilities: capabilities)
  let machine = vmxMachine()
  let (pool, lease) = admissionPool()
  var admitted = 0
  for _ in 0..<1_024 {
    if X64VMXGuestRunAdmission(
      system: system, eptp: admissionEPTP, lease: lease,
      machine: machine, systemCapabilities: capabilities, pool: pool) != nil
    {
      admitted += 1
    }
  }
  #expect(admitted == 1_024)
}
