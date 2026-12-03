import KCore

/// Validate one machine-wide ASID width. aarch64 implements either eight or
/// sixteen ASID bits, reported by ID_AA64MMFR0_EL1.ASIDBits; no other width is
/// architecturally valid for Tarwin's EL2&0 stage-one translation regime.
@_semantics("tarwin.context.any")
public func armASIDWidthValid(_ bits: UInt8) -> Bool {
  bits == 8 || bits == 16
}

/// Whether `asid` is representable in the machine-wide width. ASID zero is a
/// valid allocation: in the VHE host regime the kernel upper-half root has no
/// ASID, so zero is not reserved for kernel translations.
@_semantics("tarwin.context.any")
public func armASIDValid(_ asid: UInt16, bits: UInt8) -> Bool {
  armASIDWidthValid(bits) && UInt32(asid) < (UInt32(1) << bits)
}

/// Construct the exact TTBR0_EL2 value for one finished user root and ASID.
/// Bits [63:48] carry the ASID and bits [47:14] the 16 KiB-aligned root. CnP
/// remains zero because use of common-not-private translation entries requires
/// separate machine-wide feature evidence and shootdown policy.
/// In the 52-bit format a root may lie below 2^52, with bits [51:48] of its
/// address in register bits [5:2].
@_semantics("tarwin.context.any")
public func armUserRootTTBR0Value(
  physicalRoot: UInt64, asid: UInt16, asidBits: UInt8, format: ArmDescriptorFormat = .bits48
) -> UInt64? {
  guard physicalRoot != 0, physicalRoot & 16383 == 0, physicalRoot < format.physicalLimit,
    armASIDValid(asid, bits: asidBits)
  else { return nil }
  return armRootRegisterAddress(physicalRoot) | UInt64(asid) << 48
}

/// Construct the TTBR0_EL2 value for a type-proven finished root.
@_semantics("tarwin.context.any")
public func armUserRootTTBR0Value(
  _ root: borrowing ArmFinishedUserRoot, asid: UInt16, asidBits: UInt8
) -> UInt64? {
  armUserRootTTBR0Value(physicalRoot: root.physical, asid: asid, asidBits: asidBits)
}

/// Identifiers a machine of the given ASID width has: the `capacity` of its
/// `ContextIDGenerations` (decision AA-050).
@_semantics("tarwin.context.any")
public func armASIDCapacity(bits: UInt8) -> Int? {
  armASIDWidthValid(bits) ? 1 << Int(bits) : nil
}

#if hasFeature(Embedded) && hasFeature(Extern) && arch(arm64) && os(none)
  @_extern(c, "tarwin_aarch64_tlbi_local_all")
  @_semantics("tarwin.context.any")
  private func invalidateLocalAll()
  @_extern(c, "tarwin_aarch64_pause")
  @_semantics("tarwin.context.any")
  private func relax()

  /// Drop every stage-one translation this CPU has cached, without
  /// broadcasting. Tell the ASID allocator with `localFlushDone(cpu:)` when
  /// this is done for a reason of the caller's own.
  @_semantics("tarwin.context.any")
  public func armInvalidateLocalStage1() { invalidateLocalAll() }

  /// The ASID this CPU runs `context` under (Tarwin §18.3: ASIDs avoid
  /// flushes on switches). Interrupts are masked and stay masked until the
  /// caller has written TTBR0_EL2 with the result. When the allocator started
  /// a new generation since this CPU last switched, the CPU's cached
  /// translations are dropped here, before the ASID can be installed.
  @_semantics("tarwin.context.any")
  public func armAssignASID(
    _ context: borrowing KernelContextID, from identifiers: borrowing ContextIDGenerations,
    cpu: Int
  ) -> UInt16 {
    let assignment = identifiers.assign(context, cpu: cpu, pause: { relax() })
    if assignment.flushLocal { invalidateLocalAll() }
    return assignment.identifier
  }

  /// Switch this CPU to `user` under the ASID the machine's allocator gives
  /// `context`, the address space's identifier word: the scheduler's form of
  /// `switchArmUserRoot(_:host:asid:asidBits:configuration:)`, with the same
  /// ownership and interrupt contract. No translation is invalidated unless
  /// a new ASID generation started since this CPU last switched.
  // Invariant: The caller of this `@unsafe` function holds both roots pinned
  // and immutable, runs with interrupts masked on CPU `cpu`, and passes the
  // identifier word of the address space `user` is the root of.
  @_semantics("tarwin.context.any")
  @unsafe public func switchArmUserRoot(
    _ user: borrowing ArmFinishedUserRoot, host: borrowing ArmFinishedKernelRoot,
    context: borrowing KernelContextID, identifiers: borrowing ContextIDGenerations, cpu: Int,
    asidBits: UInt8, configuration: ArmEL2TranslationConfiguration
  ) -> Bool {
    guard armASIDCapacity(bits: asidBits) == identifiers.capacity else { return false }
    let asid = armAssignASID(context, from: identifiers, cpu: cpu)
    return unsafe switchArmUserRoot(
      user, host: host, asid: asid, asidBits: asidBits, configuration: configuration)
  }
#endif
