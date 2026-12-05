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

  fileprivate init(processorCount: Int, bootHardwareID: UInt64) {
    self.processorCount = processorCount
    self.bootHardwareID = bootHardwareID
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

  fileprivate init(processorCount: Int, bootHardwareID: UInt64) {
    self.processorCount = processorCount
    self.bootHardwareID = bootHardwareID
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

  fileprivate init(processorCount: Int, bootHardwareID: UInt64) {
    self.processorCount = processorCount
    self.bootHardwareID = bootHardwareID
  }
}

/// Architecture-tagged proof of the kernel-entry processor invariant. The
/// tag lets boot-handoff composition reject evidence gathered for the wrong
/// machine instead of treating every proof as interchangeable.
public enum SecondaryProcessorHold: Equatable, Sendable {
  case aarch64(AArch64SecondaryCPUHold)
  case x64(X64ApplicationProcessorHold)
  case rv64(RV64SecondaryHartHold)
}

/// Admit fresh PSCI evidence as an aarch64 secondary-hold proof. In addition
/// to the per-processor states, the packed PSCI_VERSION value must satisfy
/// Tarwin's mandatory PSCI 1.1 floor. `powerState` is invoked exactly by the
/// underlying inventory validator; it must not cache or reuse an answer for a
/// different processor.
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
    processorCount: inventory.count, bootHardwareID: bootHardwareID)
}

/// Admit fresh x64 application-processor start evidence as a hold proof.
public func admitX64ApplicationProcessorHold(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  startState: (UInt64) -> X64ProcessorStartState?
) -> X64ApplicationProcessorHold? {
  guard x64ApplicationProcessorsHeld(
    inventory: inventory, bootHardwareID: bootHardwareID, startState: startState)
  else { return nil }
  return X64ApplicationProcessorHold(
    processorCount: inventory.count, bootHardwareID: bootHardwareID)
}

/// Admit fresh SBI HSM evidence as an rv64 secondary-hart hold proof.
public func admitRV64SecondaryHartHold(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  hartStatus: (UInt64) -> RVHartPowerState?
) -> RV64SecondaryHartHold? {
  guard rvSecondaryHartsHeld(
    inventory: inventory, bootHardwareID: bootHardwareID, hartStatus: hartStatus)
  else { return nil }
  return RV64SecondaryHartHold(
    processorCount: inventory.count, bootHardwareID: bootHardwareID)
}
