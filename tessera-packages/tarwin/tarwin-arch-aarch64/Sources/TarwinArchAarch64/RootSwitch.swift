#if hasFeature(Embedded) && hasFeature(Extern) && arch(arm64) && os(none)
  @_extern(c, "tarwin_w1_switch_user_root")
  @_semantics("tarwin.context.any")
  private func switchDirect(_ user: UInt64, _ host: UInt64) -> UInt32
  @_extern(c, "tarwin_w1_switch_user_root_tagged")
  @_semantics("tarwin.context.any")
  private func switchDirectTagged(_ user: UInt64, _ host: UInt64) -> UInt32
  @_extern(c, "tarwin_w1_switch_guarded_root")
  @_semantics("tarwin.context.any")
  private func switchGuarded(_ user: UInt64, _ host: UInt64) -> UInt32
  @_extern(c, "tarwin_w1_switch_guarded_root_tagged")
  @_semantics("tarwin.context.any")
  private func switchGuardedTagged(_ user: UInt64, _ host: UInt64) -> UInt32
  @_extern(c, "tarwin_w1_switch_user_root_configured")
  @_semantics("tarwin.context.any")
  private func switchDirectConfigured(
    _ user: UInt64, _ host: UInt64, _ tcr: UInt64, _ tcr2: UInt64,
    _ pir: UInt64, _ pire0: UInt64, _ mair: UInt64
  ) -> UInt32
  @_extern(c, "tarwin_w1_switch_guarded_root_configured")
  @_semantics("tarwin.context.any")
  private func switchGuardedConfigured(
    _ user: UInt64, _ host: UInt64, _ tcr: UInt64, _ tcr2: UInt64,
    _ pir: UInt64, _ pire0: UInt64, _ mair: UInt64
  ) -> UInt32
  @_extern(c, "tarwin_w1_check_host_write")
  @_semantics("tarwin.context.any")
  private func checkHostWrite(_ root: UInt64, _ virtual: UInt64, _ physical: UInt64) -> UInt32
#endif

@_semantics("tarwin.context.any")
private func armRootSwitchWitnesses(
  layout: ArmPermissionLayout, configuration: ArmEL2TranslationConfiguration
) -> (tcr2: UInt64, pir: UInt64, pire0: UInt64)? {
  // Layout consistency, not overlay policy: TCR2_EL2.PIE (bit 1) is exactly
  // the guarded layout's indirection enable, while machine-wide overlay
  // evidence may add TCR2_EL2.POE in either layout through the configuration
  // constructor. The assembly boundary still requires the live register to
  // equal the witnessed value exactly, so a configuration bit the machine
  // does not implement can never publish a root.
  switch layout {
  case .direct:
    guard configuration.permissionIndirection == nil,
      configuration.userPermissionIndirection == nil
    else { return nil }
    if let tcr2 = configuration.translationControl2, tcr2 & 2 != 0 { return nil }
  case .guarded:
    guard let tcr2 = configuration.translationControl2, tcr2 & 2 != 0,
      configuration.permissionIndirection == ArmPermissionLayout.pir,
      configuration.userPermissionIndirection == ArmPermissionLayout.pire0
    else { return nil }
  }
  return (
    configuration.translationControl2 ?? UInt64.max,
    configuration.permissionIndirection ?? 0,
    configuration.userPermissionIndirection ?? 0
  )
}

extension ArmFinishedKernelRoot {
  /// Check the live EL2 translation of an upper-half 16 KiB frame before
  /// the first write. Keep this immutable root active on this CPU through
  /// use. This checks one host VA, not aliases, DMA or process ownership.
  @_semantics("tarwin.context.any")
  @unsafe public func permitsLocalWrite(virtual: UInt64, physical frame: UInt64) -> Bool {
    guard virtual >= armKernelHalfBase(format: format), frame != 0,
      frame < format.physicalLimit,
      (virtual | frame) & 16383 == 0 else { return false }
    #if hasFeature(Embedded) && hasFeature(Extern) && arch(arm64) && os(none)
      return checkHostWrite(physical, virtual, frame) == 1
    #else
      return false
    #endif
  }
}

/// Boot CPU with exclusive ownership of both pinned, immutable roots.
/// The host root must already be active with its exact permission bank.
/// Keep interrupts masked and install the new CPU context before release.
/// No EL0 entry, process-key/GCSPR installation or root retirement here.
///
/// This compatibility form carries no address-space tag. The assembly entry
/// invalidates local lower-half translations before publication so that two
/// distinct processes cannot alias one another through untagged ASID zero;
/// schedulers must use the ASID-labelled overload below.
@_semantics("tarwin.context.any")
@unsafe public func switchArmUserRoot(
  _ user: borrowing ArmFinishedUserRoot, host: borrowing ArmFinishedKernelRoot
) -> Bool {
  guard user.physical != host.physical, user.layout == host.layout else { return false }
  #if hasFeature(Embedded) && hasFeature(Extern) && arch(arm64) && os(none)
    switch user.layout {
    case .direct: return switchDirect(user.physical, host.physical) == 1
    case .guarded: return switchGuarded(user.physical, host.physical) == 1
    }
  #else
    return false
  #endif
}

/// ASID-aware user root switch under the same ownership and interrupt contract
/// as `switchArmUserRoot(_:host:)`. The caller owns the machine-wide ASID
/// allocation and must have completed the required ASID invalidation before
/// reusing a released value. Distinct live roots must use distinct ASIDs on a
/// CPU; equal root/ASID pairs may retain translations across switches.
@_semantics("tarwin.context.any")
@unsafe public func switchArmUserRoot(
  _ user: borrowing ArmFinishedUserRoot, host: borrowing ArmFinishedKernelRoot,
  asid: UInt16, asidBits: UInt8
) -> Bool {
  guard user.physical != host.physical, user.layout == host.layout,
    let tagged = armUserRootTTBR0Value(user, asid: asid, asidBits: asidBits)
  else { return false }
  #if hasFeature(Embedded) && hasFeature(Extern) && arch(arm64) && os(none)
    switch user.layout {
    case .direct: return switchDirectTagged(tagged, host.physical) == 1
    case .guarded: return switchGuardedTagged(tagged, host.physical) == 1
    }
  #else
    return false
  #endif
}

/// ASID-aware root replacement that additionally proves the live translation
/// control state at the assembly boundary. `configuration` must be the exact
/// machine-wide value used to program this CPU before the MMU was enabled.
/// The primitive rejects mismatched TCR/MAIR/TCR2/PIR witnesses, unmasked
/// exceptions, absent PAN, a wrong host TTBR1 and low-half kernel execution
/// state rather than silently publishing under inherited firmware meaning.
@_semantics("tarwin.context.any")
@unsafe public func switchArmUserRoot(
  _ user: borrowing ArmFinishedUserRoot, host: borrowing ArmFinishedKernelRoot,
  asid: UInt16, asidBits: UInt8, configuration: ArmEL2TranslationConfiguration
) -> Bool {
  guard user.physical != host.physical, user.layout == host.layout,
    let tagged = armUserRootTTBR0Value(user, asid: asid, asidBits: asidBits),
    let hostRoot = armKernelRootTTBR1Value(physicalRoot: host.physical),
    let witnesses = armRootSwitchWitnesses(layout: user.layout, configuration: configuration)
  else { return false }
  #if hasFeature(Embedded) && hasFeature(Extern) && arch(arm64) && os(none)
    switch user.layout {
    case .direct:
      return switchDirectConfigured(
        tagged, hostRoot, configuration.translationControl, witnesses.tcr2,
        witnesses.pir, witnesses.pire0, configuration.memoryAttributes
      ) == 1
    case .guarded:
      return switchGuardedConfigured(
        tagged, hostRoot, configuration.translationControl, witnesses.tcr2,
        witnesses.pir, witnesses.pire0, configuration.memoryAttributes
      ) == 1
    }
  #else
    return false
  #endif
}
