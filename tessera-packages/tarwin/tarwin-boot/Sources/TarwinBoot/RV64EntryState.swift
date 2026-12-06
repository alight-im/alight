/// The supervisor privilege modes Tarwin may enter on RV64. Architecture code
/// maps unknown, transitional or unavailable privilege evidence to nil before
/// calling the validator.
public enum RV64KernelEntryPrivilege: UInt64 {
  case supervisor = 0
  case hypervisorSupervisor = 1
}

/// Live RV64 control and register evidence at the kernel-entry instruction.
/// The boot path supplies these values atomically at handoff; cached or later
/// reads are not entry evidence.
public struct RV64KernelEntryEvidence {
  /// The supervisor privilege mode the hart enters in.
  public let privilege: RV64KernelEntryPrivilege
  /// Raw `satp`; its MODE field must select bare translation at handoff.
  public let satp: UInt64
  /// Raw `sstatus`; supervisor interrupts must be globally disabled.
  public let sstatus: UInt64
  /// Register `a0` at the entry instruction; must equal `bootHartID`.
  public let a0: UInt64
  /// Register `a1` at the entry instruction; must equal `tbibPhysical`.
  public let a1: UInt64
  /// The firmware inventory's hardware ID of the boot hart.
  public let bootHartID: UInt64
  /// Physical base address of the Tarwin boot information block the boot
  /// path claims to have handed over; must be page-aligned.
  public let tbibPhysical: UInt64

  /// Capture one atomic entry-state sample. The caller supplies raw register
  /// values; validation of every invariant is `rv64KernelEntryStateValid`.
  public init(
    privilege: RV64KernelEntryPrivilege, satp: UInt64, sstatus: UInt64, a0: UInt64,
    a1: UInt64, bootHartID: UInt64, tbibPhysical: UInt64
  ) {
    self.privilege = privilege
    self.satp = satp
    self.sstatus = sstatus
    self.a0 = a0
    self.a1 = a1
    self.bootHartID = bootHartID
    self.tbibPhysical = tbibPhysical
  }
}

/// The exact reason one RV64 kernel-entry state sample is not §6.6 evidence.
public enum RV64KernelEntryStateFailure: Error, Equatable, Sendable {
  /// `satp` is not zero, so the hart did not enter in bare translation.
  case translationNotBare(satp: UInt64)
  /// Supervisor interrupts are globally enabled in `sstatus`.
  case supervisorInterruptsEnabled(sstatus: UInt64)
  /// `a0` does not carry the inventory's boot-hart hardware identity.
  case hartRegisterMismatch(a0: UInt64, bootHartID: UInt64)
  /// `a1` does not carry the same physical block address.
  case handoffRegisterMismatch(a1: UInt64, tbibPhysical: UInt64)
  /// The claimed boot-information-block physical base is not 4 KiB aligned.
  case misalignedBootInformationBlock(address: UInt64)
}

/// Validate the RV64 §6.6 kernel-entry state with exact failure evidence:
/// supervisor or hypervisor-extended supervisor mode, bare translation,
/// supervisor interrupts globally disabled, `a0` the boot hart ID and `a1`
/// the aligned TBIB physical address. Other-hart hold evidence is the
/// separate processor inventory check; this validator proves only the
/// entering hart's state.
public func checkRV64KernelEntryState(
  _ evidence: RV64KernelEntryEvidence
) -> Result<Void, RV64KernelEntryStateFailure> {
  guard evidence.satp == 0 else { return .failure(.translationNotBare(satp: evidence.satp)) }
  guard evidence.sstatus & 2 == 0 else {
    return .failure(.supervisorInterruptsEnabled(sstatus: evidence.sstatus))
  }
  guard evidence.a0 == evidence.bootHartID else {
    return .failure(.hartRegisterMismatch(a0: evidence.a0, bootHartID: evidence.bootHartID))
  }
  guard evidence.a1 == evidence.tbibPhysical else {
    return .failure(
      .handoffRegisterMismatch(a1: evidence.a1, tbibPhysical: evidence.tbibPhysical))
  }
  guard evidence.tbibPhysical & 4095 == 0 else {
    return .failure(.misalignedBootInformationBlock(address: evidence.tbibPhysical))
  }
  return .success(())
}

/// Boolean compatibility form of `checkRV64KernelEntryState` for callers
/// already on the terminal bad-boot path. New boot composition uses the
/// checked form so the exact architectural refusal remains public evidence.
public func rv64KernelEntryStateValid(_ evidence: RV64KernelEntryEvidence) -> Bool {
  guard case .success = checkRV64KernelEntryState(evidence) else { return false }
  return true
}
