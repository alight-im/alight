/// Kernel control-flow-integrity constants for the aarch64 entry shim.
///
/// Tarwin §6.7 requires PAN, BTI and PAC keys to be live on every CPU before
/// any other kernel code runs. The entry shim derives the boot CPU's keys
/// from the Appendix A.1 TBIB entropy seed, publishes them in
/// `tarwin_aarch64_pac_key_storage` and enables the SCTLR_EL2 key classes and
/// branch-target identification. This file is the Swift-visible half of that
/// contract: exact layout, the SCTLR bit composition, key-material validation
/// and a reference derivation composition can use to cross-check the shim's
/// published key storage against the TBIB it was handed.
public enum ArmKernelPACKeyLayout {
  /// Storage order is APIA, APIB, APDA, APDB, APGA, low word then high word.
  public static let apiaLo = 0
  public static let apiaHi = 8
  public static let apibLo = 16
  public static let apibHi = 24
  public static let apdaLo = 32
  public static let apdaHi = 40
  public static let apdbLo = 48
  public static let apdbHi = 56
  public static let apgaLo = 64
  public static let apgaHi = 72
  public static let size = 80
  public static let wordCount = size / 8

  /// Key blocks are byte sequences with eight-byte words; the assembly reads
  /// them with aligned doubleword pairs. Cache-line alignment of the boot
  /// storage itself is an assembly property, not a handoff requirement.
  public static let handoffAlignment = 8

  /// Validate the scalar shape of a key block about to be published into a
  /// secondary CPU handoff. Page ownership, lifetime and the physical
  /// contiguity of the block are boot-composition proofs.
  @_semantics("tarwin.context.any")
  public static func validateHandoff(keysPhysical: UInt64) -> Bool {
    keysPhysical != 0 && keysPhysical & UInt64(handoffAlignment - 1) == 0
  }

  /// A machine-wide key set whose eighty bytes are all zero is a derivation
  /// or copy failure, never valid key material. The entry shim applies the
  /// same reduction before installing anything.
  // Invariant: `words.count >= 10` is checked first, so indices 0 through 9
  // exist.
  @_semantics("tarwin.context.any")
  public static func keyMaterialIsNonzero(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard words.count >= wordCount else { return false }
    var reduction: UInt64 = 0
    for index in 0..<wordCount { unsafe reduction |= words[index] }
    return reduction != 0
  }
}

/// SCTLR_EL2 control-flow-integrity bits installed by the entry shim: EnDB
/// (26), EnDA (27), EnIB (30), EnIA (31) enable every pointer-authentication
/// key class for EL2 execution and BT (36) enables branch-target
/// identification. BT0 is deliberately absent: EL0 forward-edge policy is a
/// process-composition decision, not an entry default.
public enum ArmControlFlowSCTLR {
  public static let enDB = UInt64(1) << 26
  public static let enDA = UInt64(1) << 27
  public static let enIB = UInt64(1) << 30
  public static let enIA = UInt64(1) << 31
  public static let bt = UInt64(1) << 36

  public static let kernelBits = enDB | enDA | enIB | enIA | bt

  /// True when a read-back SCTLR_EL2 value has every kernel control-flow bit
  /// the shim programs. Other bits are composition state and are not masked
  /// off here: callers compare the bits they own, never whole registers.
  @_semantics("tarwin.context.any")
  public static func kernelControlFlowEnabled(in sctlr: UInt64) -> Bool {
    sctlr & kernelBits == kernelBits
  }
}

/// SCTLR_EL2 BT0 (35), the host-regime control that enforces branch-target
/// identification for EL0 execution through guarded executable user leaves.
/// The entry shim deliberately leaves it clear until process composition has
/// admitted the baseline and chosen how user text is guarded. Tarwin's user
/// images carry BTI landing pads; BT0 is per-CPU control state for that
/// composition policy, not per-thread frame state.
public enum ArmUserBranchTargetControl {
  public static let bt0Bit = UInt64(1) << 35

  /// Preserve every unrelated system-control field exactly while adding BT0.
  @_semantics("tarwin.context.any")
  public static func controlWrite(current: UInt64) -> UInt64 {
    current | bt0Bit
  }

  @_semantics("tarwin.context.any")
  public static func enabled(in control: UInt64) -> Bool {
    control & bt0Bit != 0
  }
}

/// Bind one runnable user frame to its process PAC bank by reference. The
/// bank is the security composition's pinned kernel-only ten-word object in
/// kernel storage order (APIA, APIB, APDA, APDB, APGA, low word first). The
/// frame deliberately receives only its address: copying the bank into every
/// trap frame would duplicate secret key material into long-lived diagnostic
/// and context storage. The bank must remain pinned, immutable, unshared and
/// kernel-only for every use of the frame, including migration and exception
/// returns after thread work.
///
/// This is part of the final user-return transition, not a loader or ordinary
/// scheduler operation. Invoke it inside the process-key borrow that selected
/// the runnable thread, after `ArmInitialState.writeTrapFrame` has constructed
/// the rest of the frame. An entirely zero bank is refused because it is
/// indistinguishable from missing key installation.
// Invariant: Both buffer shapes, the frame base's sixteen-byte alignment and
// the bank base's eight-byte alignment are checked before the single aligned
// word store at `ArmTrapLayout.userPACKeyBank`, which lies below
// `ArmTrapLayout.size`. The caller of this `@unsafe` function owns both
// objects exclusively and vouches for the bank lifetime contract above.
@_semantics("tarwin.context.any")
@unsafe public func bindArmUserPACKeyBank(
  _ bank: UnsafeBufferPointer<UInt64>, toFrame frame: UnsafeMutableRawBufferPointer
) -> Bool {
  guard frame.count >= ArmTrapLayout.size, let frameBase = frame.baseAddress,
    UInt(bitPattern: frameBase) & 15 == 0,
    bank.count == ArmKernelPACKeyLayout.wordCount,
    let bankBase = bank.baseAddress,
    UInt(bitPattern: bankBase) & UInt(ArmKernelPACKeyLayout.handoffAlignment - 1) == 0,
    ArmKernelPACKeyLayout.keyMaterialIsNonzero(bank)
  else { return false }
  unsafe frameBase.storeBytes(
    of: UInt64(UInt(bitPattern: bankBase)), toByteOffset: ArmTrapLayout.userPACKeyBank,
    as: UInt64.self)
  return true
}

/// FEAT_EPAN system-control composition. EPAN is SCTLR_EL2 bit 57 in the
/// EL2&0 host regime: with PAN active it extends privileged-access exclusion
/// to pages executable by EL0, closing the privileged-data-access hole left by
/// baseline PAN for execute-only user memory. The encoding does not exist
/// before FEAT_PAN3, so publication is conditional on machine-wide optional
/// feature evidence and never part of the unconditional kernel CFI bit set.
public enum ArmEnhancedPrivilegedAccessControl {
  public static let epanBit = UInt64(1) << 57

  /// Replace no baseline state: the optional bit is simply added to the exact
  /// current SCTLR_EL2 value read by composition. All other fields belong to
  /// their own validated control paths.
  @_semantics("tarwin.context.any")
  public static func controlWrite(current: UInt64) -> UInt64 {
    current | epanBit
  }

  @_semantics("tarwin.context.any")
  public static func enabled(in control: UInt64) -> Bool {
    control & epanBit != 0
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Publish process PAC key separation to this CPU's exception entry.
  ///
  /// Publication is a bring-up transition after the machine's mandatory
  /// baseline has been admitted and this CPU's kernel CFI control bits have
  /// read back exactly, before this CPU enters the first user thread under
  /// the gate. False means either proof is absent, no per-CPU control block
  /// is installed, or this CPU is inside an exception frame captured before
  /// the gate. It deliberately writes no key register: the kernel bank
  /// is already live, and each user frame carries only a reference to its
  /// process bank for the entry/exit transition to install.
  // Invariant: The caller of this `@unsafe` function vouches that TPIDR_EL1
  // holds this CPU's installed block, whose first variable is the control
  // words (`ArmPerCPUSection.control`, byte zero of every block), pinned
  // private kernel memory, and that the thread cannot move to another CPU
  // between the read of the base and the store (it runs before scheduling
  // or with migration disabled). The control block is sixteen-byte aligned,
  // so the variable is inside the block and aligned.
  @_semantics("tarwin.context.any")
  @unsafe public func armPublishUserPACKeySeparation(machineSupported: Bool) -> Bool {
    guard
      let control = unsafe UnsafeMutablePointer<ArmPerCPUControl>(
        bitPattern: UInt(armPerCPUBase()))
    else { return false }
    let current = unsafe control.pointee.userGCS
    let nesting = unsafe control.pointee.exceptionNesting
    let kernelControlFlowEnabled = ArmControlFlowSCTLR.kernelControlFlowEnabled(
      in: armReadEL2SystemControl())
    guard
      let publication = ArmPerCPUControl.userPACKeySeparationPublicationWord(
        current: current, machineSupported: machineSupported,
        kernelControlFlowEnabled: kernelControlFlowEnabled, exceptionNesting: nesting)
    else { return false }
    unsafe control.pointee.userGCS = publication
    return true
  }

  /// Enable branch-target identification for user execution on this CPU.
  ///
  /// This is a bring-up transition after the entry shim's mandatory BTI/PAC
  /// admission has already read back in live SCTLR_EL2 state. Exact readback
  /// is required: BT0, rather than a successful write request, is the only
  /// evidence that user guarded pages now enforce their landing pads. False
  /// means the kernel control-flow bits are not live, so no supported entry
  /// admission happened on this CPU.
  @_semantics("tarwin.context.any")
  public func armEnableUserBranchTargetIdentification() -> Bool {
    let current = armReadEL2SystemControl()
    guard ArmControlFlowSCTLR.kernelControlFlowEnabled(in: current) else { return false }
    armWriteEL2SystemControl(ArmUserBranchTargetControl.controlWrite(current: current))
    return ArmUserBranchTargetControl.enabled(in: armReadEL2SystemControl())
  }

  /// Publish EPAN after the machine-wide FEAT_PAN3 intersection has been
  /// proven. Exact readback is required because writing a bit that does not
  /// exist on the implementation cannot be treated as admission evidence.
  @_semantics("tarwin.context.any")
  public func armEnableEnhancedPrivilegedAccessNever(
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard machineWideFeatures.contains(.epan) else { return false }
    armWriteEL2SystemControl(
      ArmEnhancedPrivilegedAccessControl.controlWrite(current: armReadEL2SystemControl())
    )
    return ArmEnhancedPrivilegedAccessControl.enabled(in: armReadEL2SystemControl())
  }
#endif

/// Reference implementation of the entry shim's key derivation. The boot
/// composition can recompute the expected key storage from the TBIB entropy
/// seed it verified and compare it word for word with the published assembly
/// storage: a mismatch means the keys in service are not the keys the boot
/// chain's entropy produced, which is fatal composition state.
///
/// The construction is the assembly contract, not a new primitive: each of
/// the ten output words combines two distinct seed words with a per-word
/// nonzero separation constant (hexadecimal digits of pi) and is diffused
/// with the splitmix64 finalizer, so every output bit depends on 128 seed
/// bits. Key separation rests on the constants because the seed itself is
/// single-purpose kernel-entropy input.
public enum ArmKernelPACKeyDerivation {
  /// APIA low through APGA high in storage order. Keeping this as a scalar
  /// rather than an Array is part of the kernel-profile contract: the table
  /// itself must exist in read-only embedded data, never in allocated storage.
  public static let outputWordCount = 10

  /// Per-output nonzero separation constant (hexadecimal digits of pi),
  /// matching the assembly macro invocations exactly.
  @_semantics("tarwin.context.any")
  public static func separationConstant(at index: Int) -> UInt64? {
    switch index {
    case 0: 0x243F_6A88_85A3_08D3
    case 1: 0x1319_8A2E_0370_7344
    case 2: 0xA409_3822_299F_31D0
    case 3: 0x082E_FA98_EC4E_6C89
    case 4: 0x4528_21E6_38D0_1377
    case 5: 0xBE54_66CF_34E9_0C6C
    case 6: 0xC0AC_29B7_C97C_50DD
    case 7: 0x3F84_D5B5_B547_0917
    case 8: 0x9216_D5D9_8979_FB1B
    case 9: 0xD131_0BA6_98DF_B5AC
    default: nil
    }
  }

  /// Seed word index pair (a, b) for one output word, matching the assembly.
  @_semantics("tarwin.context.any")
  public static func inputPair(at index: Int) -> (Int, Int)? {
    switch index {
    case 0: (0, 3)
    case 1: (1, 4)
    case 2: (2, 5)
    case 3: (3, 6)
    case 4: (4, 7)
    case 5: (5, 0)
    case 6: (6, 1)
    case 7: (7, 2)
    case 8: (0, 3)
    case 9: (1, 4)
    default: nil
    }
  }

  @inline(never)
  @_semantics("tarwin.context.any")
  private static func splitmix64Finalizer(_ input: UInt64) -> UInt64 {
    var z = input
    z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z &>> 31)
  }

  /// Derive one output word. `seed` is the eight-word TBIB entropy seed and
  /// `outputIndex` selects APIA low through APGA high in storage order.
  // Invariant: `seed.count >= 8` is checked first and `inputPair(at:)` returns
  // indices below 8.
  @_semantics("tarwin.context.any")
  public static func deriveWord(seed: UnsafeBufferPointer<UInt64>, outputIndex: Int) -> UInt64? {
    guard seed.count >= 8, outputIndex >= 0, outputIndex < outputWordCount,
      let (a, b) = inputPair(at: outputIndex),
      let separationConstant = separationConstant(at: outputIndex)
    else { return nil }
    let input = unsafe seed[a] ^ seed[b] ^ separationConstant
    return splitmix64Finalizer(input)
  }

  /// Derive the complete ten-word key block into caller-owned storage.
  /// Returns false without partial publication when either buffer is short
  /// or the seed is entirely zero, matching the shim's fail-closed rule.
  // Invariant: `seed.count >= 8` and `out.count >= 10` are checked first, so
  // `seed[0..<8]` and `out[0..<10]` exist.
  @_semantics("tarwin.context.any")
  public static func derive(
    seed: UnsafeBufferPointer<UInt64>,
    into out: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard seed.count >= 8, out.count >= 10 else { return false }
    var reduction: UInt64 = 0
    for index in 0..<8 { unsafe reduction |= seed[index] }
    guard reduction != 0 else { return false }
    for index in 0..<10 {
      guard let word = unsafe deriveWord(seed: seed, outputIndex: index) else { return false }
      unsafe out[index] = word
    }
    return true
  }
}
