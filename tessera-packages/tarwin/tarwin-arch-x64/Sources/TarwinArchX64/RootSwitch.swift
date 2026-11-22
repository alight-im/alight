/// Architectural CR3 encoding for one x64 address-space root.  When
/// CR4.PCIDE is active, CR3[11:0] is the 12-bit PCID and CR3[63] is the
/// no-flush bit; Tarwin never uses the legacy PWT/PCD forms because the
/// first-level table memory type stays write-back.  PCID allocation and the
/// shootdown generation protocol remain memory-composition work.
@_semantics("tarwin.context.any")
public func x64CR3Value(
  rootPhysical: UInt64, paBits: UInt8, pcid: UInt16, pcidEnabled: Bool, noFlush: Bool
) -> UInt64? {
  guard paBits >= 32 && paBits <= 52, rootPhysical != 0, rootPhysical & 4095 == 0,
    rootPhysical < UInt64(1) << UInt64(paBits), pcid & 0xf000 == 0
  else { return nil }
  guard pcidEnabled else {
    // Without PCIDE the low twelve bits carry legacy control/reserved fields
    // and bit 63 reads as zero. Tarwin's write-back table policy encodes all
    // of them as zero.
    guard pcid == 0, !noFlush else { return nil }
    return rootPhysical
  }
  return rootPhysical | UInt64(pcid) | (noFlush ? UInt64(1) << 63 : 0)
}

extension X64FinishedUserRoot {
  /// Encode this finished root for activation in one PCID context.  The
  /// caller owns PCID allocation, has already proved that the root contains
  /// the kernel upper half required by Tarwin's single-CR3 model, and chooses
  /// noFlush only when the shootdown protocol permits preserving this PCID's
  /// translations across the switch.
  @_semantics("tarwin.context.any")
  public func cr3Value(pcid: UInt16, pcidEnabled: Bool, noFlush: Bool) -> UInt64? {
    x64CR3Value(
      rootPhysical: physical, paBits: paBits, pcid: pcid, pcidEnabled: pcidEnabled,
      noFlush: noFlush)
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_cr3") private func writeCR3ForRootSwitch(_ value: UInt64)

  /// Activate one validated x64 root on this CPU.  Interrupt exclusion,
  /// per-CPU root lifetime, PCID ownership and any required shootdown are
  /// scheduler/memory composition invariants; this primitive performs only
  /// the architectural CR3 write.
  @_semantics("tarwin.context.any")
  @unsafe public func activateX64UserRoot(
    rootPhysical: UInt64, paBits: UInt8, pcid: UInt16, pcidEnabled: Bool, noFlush: Bool
  ) -> Bool {
    guard let value = x64CR3Value(
      rootPhysical: rootPhysical, paBits: paBits, pcid: pcid, pcidEnabled: pcidEnabled,
      noFlush: noFlush)
    else { return false }
    writeCR3ForRootSwitch(value)
    return true
  }

  /// Activate a finished root whose physical width travels with the builder.
  // Invariant: Forwards to the checked `@unsafe` overload with the physical
  // root and width the finished builder carries; the caller vouches the root
  // is complete and that the shootdown protocol permits `noFlush`.
  @_semantics("tarwin.context.any")
  @unsafe public func activateX64UserRoot(
    _ root: borrowing X64FinishedUserRoot, pcid: UInt16, pcidEnabled: Bool, noFlush: Bool
  ) -> Bool {
    unsafe activateX64UserRoot(
      rootPhysical: root.physical, paBits: root.paBits, pcid: pcid,
      pcidEnabled: pcidEnabled, noFlush: noFlush)
  }
#endif
