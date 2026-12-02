/// PSCI CPU_ON/CPU_OFF use the MPIDR affinity fields, not the raw register.
/// AArch64 MPIDR_EL1 also carries control bits (notably bit 31), so accepting
/// a raw value here would reject every CPU read directly from hardware.
public func armPSCIAffinityID(rawMPIDR: UInt64) -> UInt64 {
  rawMPIDR & 0x0000_00ff_00ff_ffff
}

/// True when a value contains only the four PSCI affinity fields.
public func armPSCIAffinityIDIsValid(_ affinity: UInt64) -> Bool {
  affinity & ~UInt64(0x0000_00ff_00ff_ffff) == 0
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_psci_smc")
  private func smc(_ fid: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

  /// For the platform's firmware-verified SMC conduit only, with exclusive
  /// control of online/offline transitions. `affinity` is the value returned
  /// by `armPSCIAffinityID(rawMPIDR:)`. An OFF result is local to this query;
  /// CPU_ON also checks PSCI's return code.
  public func armSMCCPUIsOff(affinity: UInt64) -> Bool {
    guard armPSCIAffinityIDIsValid(affinity) else { return false }
    let version = UInt32(truncatingIfNeeded: smc(0x8400_0000, 0, 0, 0))
    return version >= 0x10001 && version < 0x80000000 && smc(0xc400_0004, affinity, 0, 0) == 1
  }

  /// The boot owner reserves the entry point, stack and boot data until
  /// the enumerated secondary has reported its state. Both CPU arguments are
  /// PSCI affinity IDs, not raw MPIDR values. Accepted != online.
  public func startOffArmSMCCPU(
    affinity: UInt64, bootAffinity: UInt64, physicalEntry: UInt64, context: UInt64
  ) -> Bool {
    guard armPSCIAffinityIDIsValid(bootAffinity), affinity != bootAffinity,
      physicalEntry != 0, physicalEntry & 3 == 0, armSMCCPUIsOff(affinity: affinity)
    else { return false }
    return smc(0xc400_0003, affinity, physicalEntry, context) == 0
  }
#endif
