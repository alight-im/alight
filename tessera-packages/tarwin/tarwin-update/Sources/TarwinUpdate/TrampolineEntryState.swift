// Tarwin §29.3 step 3: the control state an entered kernel inherits from
// the reserved trampoline. The state is separate from the architectural
// entry contract of §6.6: the latter says where the boot information block
// and translation mode are, while these predicates prove that control-flow,
// supervisor-access and stale translation state of the kernel being replaced
// did not cross the jump. They are allocation-free so the entered kernel, a
// hosted test or a reference-ISA probe can use them before trusting the handoff.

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
  /// `pan` is the raw PSTATE.PAN value at the same instruction and must be
  /// zero: section 6.7 has the entered kernel enable privileged-access-never
  /// itself before any other kernel code, rather than inheriting the old
  /// kernel's access policy. `tco` is the raw PSTATE.TCO value where memory
  /// tagging is implemented, and zero where it is not; checking override is
  /// memory-protection state the new kernel chooses only with its own MTE
  /// composition. SCTLR_EL2 BT0 (35), the tag-check modes and allocation-tag
  /// access controls (bits 43 through 38) and EPAN (57) are composition-owned
  /// optional protection controls and must likewise be clear. `gcscrEL2` and
  /// `gcscre0EL1` are the two GCS controls when ID_AA64PFR1_EL1.GCS is
  /// implemented, and zero when it is not; they must be exactly zero, since
  /// even one enable or locked bit would make the first calls of the new
  /// kernel use guarded-control-stack state owned by the old kernel.
  public static func aarch64Neutral(
    sctlrEL2: UInt64, pan: UInt64, tco: UInt64, gcscrEL2: UInt64, gcscre0EL1: UInt64
  ) -> Bool {
    let controls: UInt64 = 1 | 4 | (1 << 26) | (1 << 27) | (1 << 30) | (1 << 31)
      | (1 << 35) | (1 << 36) | (0x3f << 38) | (1 << 57)
    return sctlrEL2 & controls == 0 && pan == 0 && tco == 0 && gcscrEL2 == 0 && gcscre0EL1 == 0
  }

  /// aarch64: whether the inherited host-regime and vector trap controls are
  /// exactly the architectural baseline.
  ///
  /// The soft-reboot handoff is not neutral if HCR_EL2 is zero: Tarwin runs
  /// at EL2 in the fixed virtualized-host-extension regime. The neutral value
  /// is therefore E2H (bit 34), RW (bit 31) and TGE (bit 27), with every
  /// optional trap, routing, second-stage and guest control clear. Once E2H
  /// is written CPTR_EL2 has its CPACR-form host layout. Both it and
  /// CPACR_EL1 must carry exactly FPEN 0b11 (bits 21 and 20), the ordinary
  /// floating-point/vector access kernel exception-frame machinery requires,
  /// with SVE, SME and every other trap control closed until the entered
  /// kernel republishes them from machine-wide evidence.
  public static func aarch64HostControlNeutral(
    hcrEL2: UInt64, cptrEL2: UInt64, cpacrEL1: UInt64
  ) -> Bool {
    let hostControl = (UInt64(1) << 34) | (UInt64(1) << 31) | (UInt64(1) << 27)
    let vectorBaseline = UInt64(3) << 20
    return hcrEL2 == hostControl && cptrEL2 == vectorBaseline && cpacrEL1 == vectorBaseline
  }

  /// aarch64: whether every pointer-authentication key register is neutral.
  ///
  /// The parameters are the five architectural banks in storage order:
  /// instruction A, instruction B, data A, data B and generic A, each as its
  /// low and high word. All ten words must be zero at the first entered
  /// instruction. The entered kernel derives, validates and installs its own
  /// nonzero bank under §6.7 before executing kernel code that relies on it;
  /// zero here is not a usable key, only proof that the replaced kernel's key
  /// material did not cross the trampoline.
  public static func aarch64PACKeyBankNeutral(
    apiaLow: UInt64, apiaHigh: UInt64,
    apibLow: UInt64, apibHigh: UInt64,
    apdaLow: UInt64, apdaHigh: UInt64,
    apdbLow: UInt64, apdbHigh: UInt64,
    apgaLow: UInt64, apgaHigh: UInt64
  ) -> Bool {
    apiaLow == 0 && apiaHigh == 0 && apibLow == 0 && apibHigh == 0
      && apdaLow == 0 && apdaHigh == 0 && apdbLow == 0 && apdbHigh == 0
      && apgaLow == 0 && apgaHigh == 0
  }

  /// x64: whether the inherited control state is neutral.
  ///
  /// CR4.CET (bit 23) is the master control-flow-integrity enable. SMEP
  /// (bit 20), SMAP (bit 21), UMIP (bit 11) and PKE (bit 22) are the
  /// protection controls section 6.7 has the entered kernel install and
  /// prove itself. PKS (bit 24) is the optional supervisor-protection-key
  /// activation of section 25.2; it is no less old-kernel access policy
  /// because a composition enables it later than the mandatory controls.
  /// PCIDE (bit 17) and PGE (bit 7) are process-context and global
  /// translation caching state which must not survive the trampoline's root
  /// switch. LASS (bit 27) is the kernel's linear-address-space separation policy
  /// and is cleared by the upper-half pre-jump helper because the low-half
  /// trampoline could not even fetch its first instruction with it active.
  /// FRED (bit 32) is the replaced kernel's event-delivery mechanism: the
  /// entered kernel must publish its own FRED or IDT entry machinery rather
  /// than inherit control of every later exception and interrupt.
  /// CR0.WP (bit 16) enforces read-only kernel memory and RFLAGS.AC (bit
  /// 18) is the aperture user-copy primitives open through SMAP and LASS.
  /// Both are therefore the replaced kernel's access policy even though they
  /// are not CR4 controls. CR4.SMXE (bit 14) and CR4.VMXE (bit 13), and
  /// EFER.SVME (bit 12), are the replaced kernel's hardware-virtualization
  /// enables; VMX/SMX operation itself must already have ended during the
  /// kernel quiesce, because the memory-free trampoline cannot perform that
  /// subsystem teardown. The trampoline closes AC before clearing SMAP,
  /// clears CET with the other CR4 controls, then clears WP before writing
  /// CR3; other architectural CR4, CR0 and EFER bits, such as PAE, PE, PG,
  /// LME, LMA and NXE, are part of long mode rather than old-kernel state.
  public static func x64Neutral(cr0: UInt64, cr4: UInt64, efer: UInt64, rflags: UInt64) -> Bool {
    cr0 & (1 << 16) == 0 && efer & (1 << 12) == 0 && rflags & (1 << 18) == 0
      && cr4 & ((UInt64(1) << 32) | (1 << 27) | (1 << 24) | (1 << 23) | (1 << 22) | (1 << 21)
        | (1 << 20) | (1 << 17) | (1 << 14) | (1 << 13) | (1 << 11) | (1 << 7)) == 0
  }

  /// x64: whether inherited hardware-debug control state is neutral.
  ///
  /// DR7 is the architectural local/global enable and condition control of
  /// all four debug slots, and DR0 through DR3 are their addresses. Every
  /// address word and every architecturally writable DR7 control bit must be
  /// zero at the entered kernel's first instruction. DR7 bit 10 is excluded
  /// because the architecture reserves it as read-as-one on implementations
  /// which enforce that fixed value; it is not an enable or condition the
  /// replaced kernel chose. The trampoline clears DR7 first so no inherited
  /// breakpoint or watchpoint can fire while its address is being removed.
  /// DR6 is deliberately not part of the proof: it is transient exception
  /// status rather than an enable or address, and its architectural reset
  /// state contains set bits, so exact zero would be the wrong contract. The
  /// debug registers exist on every x64 processor admitted to long mode, so
  /// neither the copied trampoline nor this predicate has an optional-feature
  /// dimension.
  public static func x64DebugControlNeutral(
    dr0: UInt64, dr1: UInt64, dr2: UInt64, dr3: UInt64, dr7: UInt64
  ) -> Bool {
    dr0 == 0 && dr1 == 0 && dr2 == 0 && dr3 == 0 && (dr7 & ~UInt64(1 << 10)) == 0
  }

  /// rv64: whether the inherited control state is neutral.
  ///
  /// `senvcfg.SSE` (bit 3) and `senvcfg.LPE` (bit 2) respectively enable
  /// shadow stacks and landing pads. Tarwin's rv64 profile makes both
  /// mechanisms mandatory, so the trampoline clears them unconditionally;
  /// the entered kernel enables and proves its own Zicfiss/Zicfilp state in
  /// the CPU bring-up order of §6.7. `senvcfg.PMM` (bits 33 and 32) is the
  /// user pointer-masking mode Tarwin never enables: inherited masking would
  /// make user/kernel address-half proofs mean something other than the
  /// architectural addresses the new kernel validated. `sstatus.SUM` (bit
  /// 18) is supervisor access to user memory, the same class of replaced
  /// access policy as aarch64 PAN and x64 SMAP; only a user-copy primitive
  /// may open it after the entered kernel installs its own state. All three
  /// controls must therefore be clear at the first entered instruction.
  public static func rv64Neutral(senvcfg: UInt64, sstatus: UInt64) -> Bool {
    senvcfg & (0xc | 0x3_0000_0000) == 0 && sstatus & (1 << 18) == 0
  }

  /// rv64: whether the inherited hypervisor control state is exactly the
  /// architectural baseline.
  ///
  /// Tarwin's rv64 profile requires the H extension and runs the kernel in
  /// HS-mode, so there is no VMXON-like global enable for the trampoline to
  /// remove. The active ownership boundary is instead the hypervisor control
  /// state that changes what the next kernel's own traps, `sret`s and guest
  /// entries mean. `hstatus` must be exactly VSXL = 2 (a 64-bit virtual
  /// supervisor) with SPV, SPVP, GVA and every trap, access and endianness
  /// control clear; in particular an inherited SPV would make the entered
  /// kernel's first `sret` continue toward virtual-supervisor state it never
  /// installed. `hgatp` must be zero so no replaced-kernel second-stage
  /// translation or VMID survives. The interrupt delegation, pending-injection,
  /// interrupt-enable, counter-access, environment-configuration,
  /// guest-external-interrupt and time-delta controls must all be zero.
  /// Guest virtual-supervisor register banks are per-machine state destroyed
  /// when the hypervisor is quiesced, while transient trap-value registers are
  /// not entry policy; neither belongs in this machine-wide baseline. There is
  /// no `htvec`: hypervisor-host traps use `stvec`, which is ordinary kernel
  /// trap composition rather than machine-control residue.
  public static func rv64HypervisorControlNeutral(
    hstatus: UInt64, hgatp: UInt64, hedeleg: UInt64, hideleg: UInt64, hvip: UInt64,
    hie: UInt64, hcounteren: UInt64, henvcfg: UInt64, hgeie: UInt64, htimedelta: UInt64
  ) -> Bool {
    hstatus == UInt64(2) << 32 && hgatp == 0 && hedeleg == 0 && hideleg == 0 && hvip == 0
      && hie == 0 && hcounteren == 0 && henvcfg == 0 && hgeie == 0 && htimedelta == 0
  }

  /// Whether the sampled non-argument integer registers are neutral.
  ///
  /// The reserved trampolines zero every integer register they can before
  /// the final branch. A sample therefore contains only registers which must
  /// be zero at the entered kernel's first instruction: it excludes the
  /// architecture's entry arguments and the one register indispensable to
  /// the indirect branch itself. Samples are padded with zeroes to 32 words,
  /// which keeps this predicate allocation-free and identical on the three
  /// reference ISAs even though their register counts differ.
  ///
  /// The probe orders are:
  ///
  /// - aarch64: `sp`, then x1 through x15 and x17 through x30; x0 is the
  ///   block argument and x16 is the branch register.
  /// - x64: `rbx`, `rcx`, `rdx`, `rsi`, `rbp`, `rsp` and r8 through r15;
  ///   `rdi` is the block argument and `rax` is the branch register.
  /// - rv64: `ra`, `sp`, `gp`, `tp`, t0 and t1, a2 through a7, s0 through
  ///   s11, and t3 through t6; a0 and a1 are the hart and block arguments
  ///   and t2 is the branch register.
  public static func integerRegisterResidueNeutral(
    _ words: borrowing InlineArray<32, UInt64>
  ) -> Bool {
    for index in words.indices where words[index] != 0 { return false }
    return true
  }
}
