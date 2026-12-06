/// Proof that the aarch64 boot path freshly established the section 6.6
/// secondary-CPU invariant for one complete firmware processor inventory.
/// Construction is limited to the admission function in this file: a caller
/// cannot downgrade a Boolean, reuse an inventory-independent assumption, or
/// substitute a version below PSCI 1.1. The architecture code supplying the
/// power-state closure must query PSCI independently for each processor after
/// the point at which no secondary may run again; this type carries the
/// admission result, not a timeout or a license to start CPUs later.
public struct AArch64SecondaryCPUHold: Equatable, Sendable {
  /// Number of processors in the complete firmware inventory the proof
  /// covers, including the boot processor.
  public let processorCount: Int
  /// Hardware identity of the boot processor, which is the one processor
  /// the invariant requires to be running.
  public let bootHardwareID: UInt64
  /// Immutable identity fingerprint of the complete inventory order the
  /// fresh power-state evidence covered. The fingerprint is not a security
  /// digest replacing authentication; it is the typestate artifact's exact
  /// binding back to the inventory shape admission just interrogated.
  let inventoryFingerprint: UInt64

  fileprivate init(processorCount: Int, bootHardwareID: UInt64, inventoryFingerprint: UInt64) {
    self.processorCount = processorCount
    self.bootHardwareID = bootHardwareID
    self.inventoryFingerprint = inventoryFingerprint
  }
}

/// Proof that every x64 application processor in one complete firmware
/// inventory was not started. The closure passed to admission must be the
/// architecture boot path's authoritative fresh INIT-SIPI-SIPI or ACPI
/// multiprocessor-wakeup evidence, never cached mutable memory.
public struct X64ApplicationProcessorHold: Equatable, Sendable {
  /// Number of processors in the complete firmware inventory the proof
  /// covers, including the boot processor.
  public let processorCount: Int
  /// x2APIC hardware identity of the boot processor, which is the one
  /// processor the invariant requires to be running.
  public let bootHardwareID: UInt64
  /// Immutable identity fingerprint of the complete inventory order the
  /// fresh start-state evidence covered.
  let inventoryFingerprint: UInt64

  fileprivate init(processorCount: Int, bootHardwareID: UInt64, inventoryFingerprint: UInt64) {
    self.processorCount = processorCount
    self.bootHardwareID = bootHardwareID
    self.inventoryFingerprint = inventoryFingerprint
  }
}

/// Proof that every non-boot rv64 hart in one complete firmware inventory is
/// stopped through SBI HSM evidence freshly supplied by architecture code.
public struct RV64SecondaryHartHold: Equatable, Sendable {
  /// Number of harts in the complete firmware inventory the proof covers,
  /// including the boot hart.
  public let processorCount: Int
  /// Hardware identity of the boot hart, which is the one hart the
  /// invariant requires to be started.
  public let bootHardwareID: UInt64
  /// Immutable identity fingerprint of the complete inventory order the
  /// fresh HSM evidence covered.
  let inventoryFingerprint: UInt64

  fileprivate init(processorCount: Int, bootHardwareID: UInt64, inventoryFingerprint: UInt64) {
    self.processorCount = processorCount
    self.bootHardwareID = bootHardwareID
    self.inventoryFingerprint = inventoryFingerprint
  }
}

/// Architecture-tagged proof of the kernel-entry processor invariant. The
/// tag lets boot-handoff composition reject evidence gathered for the wrong
/// machine instead of treating every proof as interchangeable.
public enum SecondaryProcessorHold: Equatable, Sendable {
  case aarch64(AArch64SecondaryCPUHold)
  case x64(X64ApplicationProcessorHold)
  case rv64(RV64SecondaryHartHold)

  /// The processor family this evidence was collected for.
  var family: ProcessorFamily {
    switch self {
    case .aarch64: return .arm64
    case .x64: return .x64
    case .rv64: return .rv64
    }
  }

  /// Number of inventory entries the evidence covers.
  var processorCount: Int {
    switch self {
    case .aarch64(let hold): return hold.processorCount
    case .x64(let hold): return hold.processorCount
    case .rv64(let hold): return hold.processorCount
    }
  }

  /// Boot processor identity the evidence proved running or started.
  var bootHardwareID: UInt64 {
    switch self {
    case .aarch64(let hold): return hold.bootHardwareID
    case .x64(let hold): return hold.bootHardwareID
    case .rv64(let hold): return hold.bootHardwareID
    }
  }

  /// Fingerprint of the immutable inventory order admission interrogated.
  var inventoryFingerprint: UInt64 {
    switch self {
    case .aarch64(let hold): return hold.inventoryFingerprint
    case .x64(let hold): return hold.inventoryFingerprint
    case .rv64(let hold): return hold.inventoryFingerprint
    }
  }
}

/// Mix one word into the inventory identity fingerprint with a final
/// avalanche step. This is immutable evidence identity inside the typestate
/// artifact, not a replacement for signed boot-set authentication.
private func mixSecondaryHoldIdentity(_ fingerprint: inout UInt64, _ word: UInt64) {
  fingerprint ^= word &+ 0x9e37_79b9_7f4a_7c15 &+ (fingerprint << 6) &+ (fingerprint >> 2)
  fingerprint ^= fingerprint >> 30
  fingerprint &*= 0xbf58_476d_1ce4_e5b9
  fingerprint ^= fingerprint >> 27
  fingerprint &*= 0x94d0_49bb_1331_11eb
  fingerprint ^= fingerprint >> 31
}

/// Fingerprint the complete immutable identity sequence of one firmware
/// processor inventory. Optional ACPI UIDs participate with a distinct
/// presence word so absent and zero are never interchangeable evidence.
func secondaryProcessorInventoryFingerprint(
  _ inventory: UnsafeBufferPointer<FirmwareProcessor>
) -> UInt64 {
  var fingerprint = UInt64(inventory.count)
  mixSecondaryHoldIdentity(&fingerprint, UInt64(inventory.count))
  for index in inventory.indices {
    let processor = inventory[index]
    mixSecondaryHoldIdentity(&fingerprint, processor.hardwareID)
    if let acpiUID = processor.acpiUID {
      mixSecondaryHoldIdentity(&fingerprint, (UInt64(1) << 63) | UInt64(acpiUID))
    } else {
      mixSecondaryHoldIdentity(&fingerprint, UInt64.max)
    }
  }
  return fingerprint
}

/// Admit fresh PSCI evidence as an aarch64 secondary-hold proof. In addition
/// to the per-processor states, the packed PSCI_VERSION value must satisfy
/// Tarwin's mandatory PSCI 1.1 floor. `powerState` is invoked exactly by the
/// underlying inventory validator; it must not cache or reuse an answer for a
/// different processor. The returned artifact is inventory-bound handoff
/// evidence for `EarlyBootComposition.admitSecondaryProcessorHold`; it is not
/// permission to start a processor later.
public func admitAArch64SecondaryCPUHold(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  packedPSCIVersion: UInt32,
  powerState: (UInt64) -> PSCIProcessorPowerState?
) -> AArch64SecondaryCPUHold? {
  guard validTarwinPSCIVersion(packedPSCIVersion),
    psciSecondaryCPUsHeld(
      inventory: inventory, bootHardwareID: bootHardwareID, powerState: powerState)
  else { return nil }
  return AArch64SecondaryCPUHold(
    processorCount: inventory.count, bootHardwareID: bootHardwareID,
    inventoryFingerprint: secondaryProcessorInventoryFingerprint(inventory))
}

/// Admit fresh x64 application-processor start evidence as a hold proof. The
/// returned artifact is inventory-bound handoff evidence for composition, not
/// permission to start an application processor later.
public func admitX64ApplicationProcessorHold(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  startState: (UInt64) -> X64ProcessorStartState?
) -> X64ApplicationProcessorHold? {
  guard x64ApplicationProcessorsHeld(
    inventory: inventory, bootHardwareID: bootHardwareID, startState: startState)
  else { return nil }
  return X64ApplicationProcessorHold(
    processorCount: inventory.count, bootHardwareID: bootHardwareID,
    inventoryFingerprint: secondaryProcessorInventoryFingerprint(inventory))
}

/// Admit fresh SBI HSM evidence as an rv64 secondary-hart hold proof. The
/// returned artifact is inventory-bound handoff evidence for composition, not
/// permission to start a hart later.
public func admitRV64SecondaryHartHold(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  hartStatus: (UInt64) -> RVHartPowerState?
) -> RV64SecondaryHartHold? {
  guard rvSecondaryHartsHeld(
    inventory: inventory, bootHardwareID: bootHardwareID, hartStatus: hartStatus)
  else { return nil }
  return RV64SecondaryHartHold(
    processorCount: inventory.count, bootHardwareID: bootHardwareID,
    inventoryFingerprint: secondaryProcessorInventoryFingerprint(inventory))
}
