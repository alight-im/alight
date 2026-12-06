// Tarwin §29.3 step 3: the control state an entered kernel inherits from
// the reserved trampoline. The state is separate from the architectural
// entry contract of §6.6: the latter says where the boot information block
// and translation mode are, while these predicates prove that control-flow
// and stale translation state of the kernel being replaced did not cross
// the jump. They are allocation-free so the entered kernel, a hosted test
// or a reference-ISA probe can use them before trusting the handoff.

/// The control state of a soft-reboot trampoline entry.
///
/// The reserved trampolines clear this state themselves; these predicates
/// are the entered kernel's independent check of the result. A zero result
/// is not a recoverable kernel error: the caller has already entered code
/// whose handoff cannot be trusted and must not continue as that kernel.
public enum SoftRebootTrampolineEntryControl {
  /// aarch64: whether the inherited control state is neutral.
  ///
  /// `sctlrEL2` is the value at the first instruction of the entered kernel.
  /// BT (bit 36), the four pointer-authentication enables (bits 31, 30, 27
  /// and 26), translation (bit 0) and data caching (bit 2) must all be
  /// clear: the first five are the old kernel's control-flow state, and the
  /// last two are the translation/caching state the trampoline owns.
  /// `gcscrEL2`
  /// and `gcscre0EL1` are the two GCS controls when ID_AA64PFR1_EL1.GCS is
  /// implemented, and zero when it is not; they must be exactly zero, since
  /// even one enable or locked bit would make the first calls of the new
  /// kernel use guarded-control-stack state owned by the old kernel.
  public static func aarch64Neutral(
    sctlrEL2: UInt64, gcscrEL2: UInt64, gcscre0EL1: UInt64
  ) -> Bool {
    let controls: UInt64 = 1 | 4 | (1 << 26) | (1 << 27) | (1 << 30) | (1 << 31) | (1 << 36)
    return sctlrEL2 & controls == 0 && gcscrEL2 == 0 && gcscre0EL1 == 0
  }

  /// x64: whether the inherited control state is neutral.
  ///
  /// CR4.CET (bit 23) is the master control-flow-integrity enable. PCIDE
  /// (bit 17) and PGE (bit 7) are process-context and global translation
  /// caching state which must not survive the trampoline's root switch. The
  /// trampoline clears all three before writing CR3; other architectural CR4
  /// bits, such as PAE, are part of long mode rather than old-kernel state.
  public static func x64Neutral(cr4: UInt64) -> Bool {
    cr4 & ((1 << 23) | (1 << 17) | (1 << 7)) == 0
  }

  /// rv64: whether the inherited control state is neutral.
  ///
  /// `senvcfg.SSE` (bit 3) and `senvcfg.LPE` (bit 2) respectively enable
  /// shadow stacks and landing pads. Tarwin's rv64 profile makes both
  /// mechanisms mandatory, so the trampoline clears them unconditionally;
  /// the entered kernel enables and proves its own Zicfiss/Zicfilp state in
  /// the CPU bring-up order of §6.7.
  public static func rv64Neutral(senvcfg: UInt64) -> Bool {
    senvcfg & 0xc == 0
  }
}
