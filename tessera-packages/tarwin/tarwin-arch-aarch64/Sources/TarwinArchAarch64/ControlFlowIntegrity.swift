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

  /// Key blocks are byte sequences with eight-byte words; the assembly reads
  /// them with aligned doubleword pairs. Cache-line alignment of the boot
  /// storage itself is an assembly property, not a handoff requirement.
  public static let handoffAlignment = 8

  /// Validate the scalar shape of a key block about to be published into a
  /// secondary CPU handoff. Page ownership, lifetime and the physical
  /// contiguity of the block are boot-composition proofs.
  public static func validateHandoff(keysPhysical: UInt64) -> Bool {
    keysPhysical != 0 && keysPhysical & UInt64(handoffAlignment - 1) == 0
  }

  /// A machine-wide key set whose eighty bytes are all zero is a derivation
  /// or copy failure, never valid key material. The entry shim applies the
  /// same reduction before installing anything.
  public static func keyMaterialIsNonzero(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard words.count >= 10 else { return false }
    var reduction: UInt64 = 0
    for index in 0..<10 { reduction |= words[index] }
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
  public static func kernelControlFlowEnabled(in sctlr: UInt64) -> Bool {
    sctlr & kernelBits == kernelBits
  }
}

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
  public static let separationConstants: [UInt64] = [
    0x243F_6A88_85A3_08D3, 0x1319_8A2E_0370_7344,
    0xA409_3822_299F_31D0, 0x082E_FA98_EC4E_6C89,
    0x4528_21E6_38D0_1377, 0xBE54_66CF_34E9_0C6C,
    0xC0AC_29B7_C97C_50DD, 0x3F84_D5B5_B547_0917,
    0x9216_D5D9_8979_FB1B, 0xD131_0BA6_98DF_B5AC,
  ]

  /// Seed word index pairs (a, b) per output word, matching the assembly.
  public static let inputPairs: [(Int, Int)] = [
    (0, 3), (1, 4), (2, 5), (3, 6), (4, 7),
    (5, 0), (6, 1), (7, 2), (0, 3), (1, 4),
  ]

  @inline(never)
  private static func splitmix64Finalizer(_ input: UInt64) -> UInt64 {
    var z = input
    z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z &>> 31)
  }

  /// Derive one output word. `seed` is the eight-word TBIB entropy seed and
  /// `outputIndex` selects APIA low through APGA high in storage order.
  public static func deriveWord(seed: UnsafeBufferPointer<UInt64>, outputIndex: Int) -> UInt64? {
    guard seed.count >= 8, outputIndex >= 0, outputIndex < 10 else { return nil }
    let (a, b) = inputPairs[outputIndex]
    let input = seed[a] ^ seed[b] ^ separationConstants[outputIndex]
    return splitmix64Finalizer(input)
  }

  /// Derive the complete ten-word key block into caller-owned storage.
  /// Returns false without partial publication when either buffer is short
  /// or the seed is entirely zero, matching the shim's fail-closed rule.
  public static func derive(
    seed: UnsafeBufferPointer<UInt64>,
    into out: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard seed.count >= 8, out.count >= 10 else { return false }
    var reduction: UInt64 = 0
    for index in 0..<8 { reduction |= seed[index] }
    guard reduction != 0 else { return false }
    for index in 0..<10 {
      guard let word = deriveWord(seed: seed, outputIndex: index) else { return false }
      out[index] = word
    }
    return true
  }
}
