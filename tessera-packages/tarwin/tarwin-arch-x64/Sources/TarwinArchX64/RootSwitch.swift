/// Architectural CR3 encoding for one x64 address-space root.  When
/// CR4.PCIDE is active, CR3[11:0] is the 12-bit PCID and CR3[63] is the
/// no-flush bit; CR3[62:61] is the address space's Linear Address Masking
/// mode. Tarwin never uses the legacy PWT/PCD forms because the first-level
/// table memory type stays write-back. PCIDs are assigned, and the no-flush
/// bit decided, by `switchX64UserRoot` in `AddressSpaceID.swift`.
@_semantics("tarwin.context.any")
public func x64CR3Value(
  rootPhysical: UInt64, paBits: UInt8, pcid: UInt16, pcidEnabled: Bool, noFlush: Bool,
  lam: X64LinearAddressMaskingMode = .disabled
) -> UInt64? {
  guard paBits >= 32 && paBits <= 52, rootPhysical != 0, rootPhysical & 4095 == 0,
    rootPhysical < UInt64(1) << UInt64(paBits), pcid & 0xf000 == 0
  else { return nil }
  guard pcidEnabled else {
    // Without PCIDE the low twelve bits carry legacy control/reserved fields
    // and bit 63 reads as zero. Tarwin's write-back table policy encodes all
    // of them as zero.
    guard pcid == 0, !noFlush else { return nil }
    return rootPhysical | lam.cr3Bits
  }
  return rootPhysical | UInt64(pcid) | (noFlush ? UInt64(1) << 63 : 0) | lam.cr3Bits
}

extension X64FinishedUserRoot {
  /// Encode this finished root for activation in one PCID context.  The
  /// caller owns PCID allocation, has already proved that the root contains
  /// the kernel upper half required by Tarwin's single-CR3 model, chooses
  /// noFlush only when the shootdown protocol permits preserving this PCID's
  /// translations across the switch, and selects a nonzero `lam` mode only
  /// from machine-wide CPUID evidence.
  @_semantics("tarwin.context.any")
  public func cr3Value(
    pcid: UInt16, pcidEnabled: Bool, noFlush: Bool,
    lam: X64LinearAddressMaskingMode = .disabled
  ) -> UInt64? {
    x64CR3Value(
      rootPhysical: physical, paBits: paBits, pcid: pcid, pcidEnabled: pcidEnabled,
      noFlush: noFlush, lam: lam)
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
    rootPhysical: UInt64, paBits: UInt8, pcid: UInt16, pcidEnabled: Bool, noFlush: Bool,
    lam: X64LinearAddressMaskingMode = .disabled
  ) -> Bool {
    guard let value = x64CR3Value(
      rootPhysical: rootPhysical, paBits: paBits, pcid: pcid, pcidEnabled: pcidEnabled,
      noFlush: noFlush, lam: lam)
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
    _ root: borrowing X64FinishedUserRoot, pcid: UInt16, pcidEnabled: Bool, noFlush: Bool,
    lam: X64LinearAddressMaskingMode = .disabled
  ) -> Bool {
    unsafe activateX64UserRoot(
      rootPhysical: root.physical, paBits: root.paBits, pcid: pcid,
      pcidEnabled: pcidEnabled, noFlush: noFlush, lam: lam)
  }
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_enter_translation") private func enterTranslation(
    _ transitionRoot: UInt64, _ continuation: UInt64, _ stackTop: UInt64, _ argument: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_enter_translation_start_address")
  private func enterTranslationStart() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_enter_translation_end_address")
  private func enterTranslationEnd() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_retire_transition_root") private func retireTransitionRoot(
    _ kernelRoot: UInt64, _ transitionRoot: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr4") private func readCR4ForRootSwitch() -> UInt64

  /// Map the pages holding the enter-translation trampoline into the
  /// transition root at the addresses they run at now. Called while the CPU
  /// still runs on the boot loader's identity map, where those addresses are
  /// physical.
  @_semantics("tarwin.context.any")
  public func x64MapEnterTrampoline(into transition: inout X64TransitionTranslation) -> Bool {
    x64MapIdentityCode(
      from: enterTranslationStart(), to: enterTranslationEnd(), into: &transition)
  }

  /// Identity-map every page holding the code in `start ..< end`, which are
  /// the addresses it runs at now.
  @_semantics("tarwin.context.any")
  func x64MapIdentityCode(
    from start: UInt64, to end: UInt64, into root: inout X64TransitionTranslation
  ) -> Bool {
    guard start < end else { return false }
    var page = start & ~4095
    let last = (end - 1) & ~4095
    while page <= last {
      guard root.mapsIdentityCode(page) || root.insertIdentityCode(physical: page)
      else { return false }
      page += 4096
    }
    return true
  }

  /// Leave the boot loader's identity map (Tarwin section 6.6) for the
  /// kernel's own tables: load `transition`, whose lower half identity-maps
  /// the trampoline and whose upper half is the kernel template's, and
  /// continue at `continuation` on `stackTop` with `argument`. Both are
  /// canonical kernel-half addresses the kernel root maps; `continuation`
  /// begins with a landing pad and never returns. Does not return on
  /// success. false means nothing changed: the paging mode of the root is
  /// not the CPU's, an address is not a kernel-half address, or the
  /// trampoline refused (interrupts on, PCIDs on, no execute-disable).
  // Invariant: The caller of this `@unsafe` function vouches that the kernel
  // half of `transition` maps `continuation` executable and the stack below
  // `stackTop` writable, and that nothing still needs the boot loader's
  // tables. The root is a finished transition root, so the trampoline's
  // pages are identity-mapped in it.
  @_semantics("tarwin.context.any")
  @unsafe public func x64EnterKernelTranslation(
    transition: borrowing X64FinishedTransitionRoot, continuation: UInt64, stackTop: UInt64,
    argument: UInt64
  ) -> Bool {
    let la57 = readCR4ForRootSwitch() & (1 << 12) != 0
    guard la57 == transition.la57,
      x64CanonicalKernelAddress(continuation, la57: la57),
      stackTop != 0, x64CanonicalKernelAddress(stackTop &- 1, la57: la57)
    else { return false }
    return enterTranslation(transition.physical, continuation, stackTop, argument) != 0
  }

  /// Drop the transition root's identity map by loading the kernel root.
  /// Refused, with nothing changed, unless `transitionRoot` is the live root
  /// and the CPU already runs entirely in the upper half (code, stack, GDT
  /// and IDT). The roots are the architectural CR3 root values published by
  /// the builders, including the AMD memory-encryption C-bit when their table
  /// backing is encrypted memory: this runs after the switch of stacks, where
  /// only the continuation's integer argument is left of the builders.
  // Invariant: The assembly verifies the live root and that execution, the
  // stack and the descriptor tables are in the upper half; the caller of
  // this `@unsafe` function vouches `kernelRoot` is the template the
  // transition root imported, so every upper-half translation is unchanged.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RetireTransitionRoot(transitionRoot: UInt64, kernelRoot: UInt64) -> Bool {
    retireTransitionRoot(kernelRoot, transitionRoot) != 0
  }
#endif
