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
  /// optional protection controls and must likewise be clear. EnRCTX (bit 10)
  /// is EL0's grant of the prediction-restriction instructions and must be
  /// closed for the same reason. `gcscrEL2` and
  /// `gcscre0EL1` are the two GCS controls when ID_AA64PFR1_EL1.GCS is
  /// implemented, and zero when it is not; they must be exactly zero, since
  /// even one enable or locked bit would make the first calls of the new
  /// kernel use guarded-control-stack state owned by the old kernel.
  public static func aarch64Neutral(
    sctlrEL2: UInt64, pan: UInt64, tco: UInt64, gcscrEL2: UInt64, gcscre0EL1: UInt64
  ) -> Bool {
    let controls: UInt64 = 1 | 4 | (1 << 10) | (1 << 26) | (1 << 27) | (1 << 30) | (1 << 31)
      | (1 << 35) | (1 << 36) | (0x3f << 38) | (1 << 57)
    return sctlrEL2 & controls == 0 && pan == 0 && tco == 0 && gcscrEL2 == 0 && gcscre0EL1 == 0
  }

  /// aarch64: whether inherited speculative-store-bypass control is fail
  /// closed.
  ///
  /// Unlike the ordinary enable bits, speculative-store-bypass neutrality is
  /// not zero. User execution of the old system may have trained or timed
  /// speculation and the entered kernel cannot establish its model-specific
  /// §25.8 composition before its first memory accesses. The trampoline
  /// therefore hands over PSTATE.SSBS set and SCTLR_EL2.DSSBS (bit 44) set,
  /// so both direct entry and the default state of a later EL2 exception are
  /// architecturally closed. FEAT_SSBS is mandatory in Tarwin's aarch64
  /// profile; there is no absent-feature dimension. The entered kernel may
  /// relax or replace this policy only after its own security composition
  /// has run.
  public static func aarch64SpeculationControlNeutral(sctlrEL2: UInt64, ssbs: UInt64) -> Bool {
    sctlrEL2 & (UInt64(1) << 44) != 0 && ssbs != 0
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

  /// aarch64: whether inherited hardware-debug control state is neutral.
  ///
  /// The four samples are fixed-width snapshots of the architecture's indexed
  /// breakpoint and watchpoint control and value registers. `breakpointCount`
  /// and `watchpointCount` are the implemented counts decoded from
  /// ID_AA64DFR0_EL1's BRPS and WPS fields; entries at or above those counts
  /// are padding because unimplemented indexed registers cannot be observed
  /// architecturally. Every implemented control and address word must be
  /// zero at the entered kernel's first instruction. `mdscrEL1` is not held
  /// to exact zero: bits such as the debug communication channel's full
  /// flags are status rather than enables. Its software-step, DCC-trap,
  /// kernel-debug, halting-debug and monitor-debug control bits are the old
  /// kernel's execution-control residue and must be clear. `mdcrEL2` is the
  /// hypervisor debug trap/routing and performance-control word and must be
  /// exactly zero, while `osdlrEL1` must be exactly zero and OSLSR_EL1.OSLK
  /// (bit 1 of `oslsrEL1`) clear: an inherited lock can make the entered
  /// kernel's own debug-register writes ineffective, and inherited MDCR state
  /// decides whose debug architecture those first instructions observe. Other
  /// OSLSR bits describe the implemented lock model rather than residue.
  ///
  /// The trampoline clears `MDCR_EL2` and both debug locks, closes
  /// `MDSCR_EL1`, clears indexed controls and then clears their addresses.
  /// That order means neither locking nor stepping or matching can remain
  /// active while the register banks are dismantled. The entered kernel's
  /// section 28.5 composition later republishes a session by writing complete
  /// control words itself.
  public static func aarch64DebugControlNeutral(
    mdscrEL1: UInt64, mdcrEL2: UInt64, osdlrEL1: UInt64, oslsrEL1: UInt64,
    breakpointCount: Int, watchpointCount: Int,
    breakpointControls: borrowing InlineArray<16, UInt64>,
    breakpointValues: borrowing InlineArray<16, UInt64>,
    watchpointControls: borrowing InlineArray<16, UInt64>,
    watchpointValues: borrowing InlineArray<16, UInt64>
  ) -> Bool {
    guard breakpointCount >= 2 && breakpointCount <= 16,
      watchpointCount >= 2 && watchpointCount <= 16
    else { return false }
    let monitorControls: UInt64 = 1 | (1 << 12) | (1 << 13) | (1 << 14) | (1 << 15)
    guard mdscrEL1 & monitorControls == 0, mdcrEL2 == 0, osdlrEL1 == 0,
      oslsrEL1 & 2 == 0
    else { return false }
    for index in 0..<breakpointCount {
      if breakpointControls[index] != 0 { return false }
      if breakpointValues[index] != 0 { return false }
    }
    for index in 0..<watchpointCount {
      if watchpointControls[index] != 0 { return false }
      if watchpointValues[index] != 0 { return false }
    }
    return true
  }

  /// aarch64: whether inherited countdown-timer control state is neutral.
  ///
  /// The four samples are the hypervisor physical and virtual timer controls
  /// of the EL2 host regime and the architectural physical and virtual timer
  /// controls of the lower exception levels. ENABLE (bit 0) is countdown
  /// execution control of the replaced kernel: a timer left armed fires into
  /// the entered kernel's first unmasked interrupt window, before its own
  /// timer composition has run. IMASK (bit 1) is the same kernel's masking
  /// policy over that control. Both must be clear. ISTATUS (bit 2) is
  /// outside the contract because the architecture makes it a read-only
  /// report of whether the timer condition is already met: it observes
  /// rather than controls, so a met condition at entry is not residue. The
  /// compare and value registers are also outside it: they cannot interrupt
  /// anything while ENABLE is clear, and the entered kernel programs its own
  /// deadline before arming a timer exactly as it does after a boot through
  /// `tarboot`. All four control registers are architectural on the admitted
  /// machine profile: the EL0 timers exist on every Armv8-A processor and
  /// the hypervisor banks exist because the fixed EL2&0 host regime is
  /// itself the ARMv8.1 virtualized-host feature.
  public static func aarch64TimerControlNeutral(
    cnthp: UInt64, cnthv: UInt64, cntp: UInt64, cntv: UInt64
  ) -> Bool {
    cnthp & 3 == 0 && cnthv & 3 == 0 && cntp & 3 == 0 && cntv & 3 == 0
  }

  /// aarch64: whether lower-exception counter access and event-stream control
  /// is neutral.
  ///
  /// In Tarwin's fixed EL2&0 host regime (HCR_EL2.E2H and TGE both set),
  /// `cnthctlEL2` rather than `CNTKCTL_EL1` controls EL0 architectural timer
  /// state. Both words must nevertheless be exactly zero. CNTHCTL_EL2 carries
  /// the live user-visible physical/virtual counter grants, timer-frame
  /// access, event-stream control and optional hypervisor counter controls;
  /// CNTKCTL_EL1 is the same policy for the non-host lower-exception regime
  /// and must not survive as dormant composition state. At EL2 that dormant
  /// register is sampled and written through its `CNTKCTL_EL12` alias. Zero
  /// is fail closed: the entered kernel republishes whichever time/counter
  /// access its own composition grants, just as it does after a boot through
  /// `tarboot`.
  public static func aarch64CounterAccessNeutral(cnthctlEL2: UInt64, cntkctlEL1: UInt64) -> Bool {
    cnthctlEL2 == 0 && cntkctlEL1 == 0
  }

  /// aarch64: whether inherited exception-vector control is neutral.
  ///
  /// `vbarEL2` is the vector base at the first instruction of the entered
  /// kernel. It must be zero: a nonzero vector is control over every later
  /// synchronous exception chosen by the kernel being replaced, whose memory
  /// the soft-reboot handoff has already made reusable. Zero is not a vector
  /// the entered kernel uses; it is the fail-closed boundary before that
  /// kernel publishes its own exception composition. An unexpected exception
  /// in that interval cannot resume meaningful execution either way, and
  /// must not enter code owned by the old kernel.
  public static func aarch64TrapVectorNeutral(vbarEL2: UInt64) -> Bool {
    vbarEL2 == 0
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
  /// than inherit control of every later exception and interrupt. TSD (bit 2)
  /// is inverted access control rather than an enable: it must be set, closing
  /// user timestamp-counter reads until the entered kernel publishes its own
  /// counter grant.
  /// CR0.WP (bit 16) enforces read-only kernel memory and RFLAGS.AC (bit
  /// 18) is the aperture user-copy primitives open through SMAP and LASS.
  /// Both are therefore the replaced kernel's access policy even though they
  /// are not CR4 controls. CR4.SMXE (bit 14) and CR4.VMXE (bit 13), and
  /// EFER.SVME (bit 12), are the replaced kernel's hardware-virtualization
  /// enables, while EFER.SCE (bit 0) is its system-call entry activation;
  /// VMX/SMX operation itself must already have ended during the
  /// kernel quiesce, because the memory-free trampoline cannot perform that
  /// subsystem teardown. CR4.FSGSBASE (bit 16) is the replaced kernel's
  /// segment-control ABI state, CR4.LAM_SUP (bit 28) its supervisor linear
  /// address masking, and CR4.LA57 (bit 12) its pager mode; tarboot's entry
  /// contract is always four-level. CR3 itself is neutral only when every
  /// non-address control bit is zero: PCID, page-write-through/cache-disable
  /// controls and the CR3-resident user LAM mode must not cross the root
  /// switch. The trampoline closes AC before clearing SMAP, clears CET with
  /// the other CR4 controls, then clears WP before writing CR3; other
  /// architectural CR4, CR0 and EFER bits, such as PAE, PE, PG, LME, LMA and
  /// NXE, are part of long mode rather than old-kernel state.
  public static func x64Neutral(
    cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64, rflags: UInt64
  ) -> Bool {
    let physicalRootMask = UInt64(0x000f_ffff_ffff_f000)
    return cr0 & (1 << 16) == 0 && cr3 & ~physicalRootMask == 0 && efer & (1 << 12) == 0
      && rflags & (1 << 18) == 0 && efer & 1 == 0 && cr4 & (1 << 2) != 0
      && cr4 & ((UInt64(1) << 32) | (1 << 28) | (1 << 27) | (1 << 24) | (1 << 23) | (1 << 22)
        | (1 << 21) | (1 << 20) | (1 << 17) | (1 << 16) | (1 << 14) | (1 << 13) | (1 << 12)
        | (1 << 11) | (1 << 7)) == 0
  }

  /// x64: whether inherited CET and FRED control-register file state is
  /// neutral.
  ///
  /// The sixteen words are, in order, `IA32_U_CET`, `IA32_S_CET`, the four
  /// `IA32_PLn_SSP` registers (PL0 also being `IA32_FRED_SSP0`),
  /// `IA32_INTERRUPT_SSP_TABLE_ADDR`, `IA32_FRED_RSP0` through
  /// `IA32_FRED_RSP3`, `IA32_FRED_STKLVLS`, `IA32_FRED_SSP1` through
  /// `IA32_FRED_SSP3` and `IA32_FRED_CONFIG`. A feature absent from the
  /// machine contributes zero padding because its register cannot be
  /// observed; the three FRED SSPs are padding unless both FRED and shadow
  /// stacks exist. Every implemented
  /// word must be exactly zero at the entered kernel's first instruction.
  /// The master CR4 enables are already proven by `x64Neutral`; these words
  /// are nevertheless residue because a later enable would otherwise revive
  /// control-flow policy, event shadow-stack targets and kernel shadow-stack
  /// pointers chosen by the kernel being replaced.
  public static func x64ControlFlowMSRNeutral(
    _ words: borrowing InlineArray<16, UInt64>
  ) -> Bool {
    for index in words.indices where words[index] != 0 { return false }
    return true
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

  /// x64: whether inherited global-descriptor-table control is neutral.
  ///
  /// The current code segment's hidden long-mode state is enough to reach
  /// the entered kernel, but a nonzero GDTR is the old kernel's ownership of
  /// every later far control transfer and descriptor use. Both base and
  /// limit must be zero: the entered kernel publishes its own table before
  /// far control transfers can be meaningful.
  public static func x64DescriptorTableNeutral(gdtBase: UInt64, gdtLimit: UInt64) -> Bool {
    gdtBase == 0 && gdtLimit == 0
  }

  /// x64: whether inherited segment-base control is neutral.
  ///
  /// FS and GS bases remain architecturally significant in long mode, and
  /// the kernel-GS base is what `swapgs` would install. Any nonzero word can
  /// name per-CPU or thread memory of the replaced kernel, so all three must
  /// be zero at entry.
  public static func x64SegmentBaseNeutral(fsBase: UInt64, gsBase: UInt64, kernelGSBase: UInt64)
    -> Bool
  {
    fsBase == 0 && gsBase == 0 && kernelGSBase == 0
  }

  /// x64: whether inherited system-call entry control is neutral.
  ///
  /// The words are STAR, LSTAR and SFMASK.
  /// Zero is inert because EFER.SCE is also clear at entry; the entered
  /// kernel writes its own complete entry composition before enabling system
  /// calls.
  public static func x64SystemCallControlNeutral(star: UInt64, lstar: UInt64, sfmask: UInt64)
    -> Bool
  {
    star == 0 && lstar == 0 && sfmask == 0
  }

  /// x64: whether inherited branch-prediction control is fail closed.
  ///
  /// Branch-prediction state is unique among the trampoline's ownership
  /// surfaces because the zero-valued register is not neutral: user code of
  /// the old system may already have trained predictors, while the entered
  /// kernel cannot install its model-specific §25.8 composition before its
  /// first instructions. The copied trampoline therefore starts the entered
  /// kernel with every enumerated stationary barrier active. `capabilities`
  /// is execution-side CPUID evidence, not data trusted from the replaced
  /// kernel: bit 0 records IBRS control, bit 1 IBPB, bit 2 RRSBA control,
  /// bit 3 BHI control, bit 4 AMD Automatic IBRS and bit 5 the AMD selective
  /// predictor barrier. IBPB and the selective barrier are commands rather
  /// than persistent state, so they have no bit in the required control
  /// value. `specCtrl` is the `IA32_SPEC_CTRL` sample at the first entered
  /// instruction where any control exists, and zero otherwise.
  ///
  /// IBRS (bit 0), RRSBA-dis-supervisor (bit 6) and BHI-dis-supervisor
  /// (bit 10) must be set exactly when their independent control exists;
  /// every other bit must be zero because Tarwin's speculation composition,
  /// not the replaced kernel, owns later policy choices. Where Automatic
  /// IBRS exists, EFER.AIBRSE (bit 21) must be set; where it does not exist the
  /// reserved control must be clear. This is deliberately
  /// stronger than a boot through firmware: firmware entry does not carry
  /// predictions trained by Tarwin user code, while soft reboot does. The
  /// entered kernel may relax or replace the stationary policy only after its
  /// own processor-model admission has run.
  public static func x64SpeculationControlNeutral(
    specCtrl: UInt64, capabilities: UInt64, efer: UInt64
  ) -> Bool {
    var required: UInt64 = 0
    if capabilities & 1 != 0 { required |= 1 }
    if capabilities & 4 != 0 { required |= 1 << 6 }
    if capabilities & 8 != 0 { required |= 1 << 10 }
    guard specCtrl == required else { return false }
    let automaticRequired = capabilities & 16 != 0
    let automaticArmed = efer & (1 << 21) != 0
    return automaticRequired == automaticArmed
  }

  /// x64: whether the inherited TSC-deadline timer is neutral.
  ///
  /// `deadline` is the `IA32_TSC_DEADLINE` value at the entered kernel's
  /// first instruction where CPUID leaf 1 reports the mode, and zero where
  /// it does not. A nonzero deadline is countdown execution control of the
  /// replaced kernel: with the local APIC's timer in TSC-deadline mode it
  /// fires through the vector the old kernel chose into the entered kernel's
  /// first unmasked interrupt window. Zero is the architectural disarmed
  /// state. The APIC's own mode, vector and count state is device state the
  /// step-3 device quiesce owns rather than part of this register boundary,
  /// so the proof is exactly the one machine-visible control word.
  public static func x64TscDeadlineNeutral(deadline: UInt64) -> Bool {
    deadline == 0
  }

  /// x64: whether inherited interrupt-descriptor-table control is neutral.
  ///
  /// `idtBase` and `idtLimit` are the architectural IDTR values at the first
  /// instruction of the entered kernel. Both must be zero. Masking RFLAGS.IF
  /// does not make an inherited table inert: synchronous exceptions and NMI
  /// still use it, and the table and handlers it names belonged to a kernel
  /// whose memory the handoff has already released. A zero-length table at
  /// base zero is fail-closed rather than serviceable state; any unexpected
  /// event before the entered kernel publishes its own FRED or IDT
  /// composition stops the machine instead of transferring control to the
  /// replaced kernel.
  public static func x64InterruptVectorNeutral(idtBase: UInt64, idtLimit: UInt64) -> Bool {
    idtBase == 0 && idtLimit == 0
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

  /// rv64: whether inherited trap-vector and interrupt-enable control is
  /// neutral.
  ///
  /// `stvec` and `sie` are the values at the first instruction of the
  /// entered kernel, and both must be zero. `stvec` chooses where every
  /// synchronous exception transfers control even while the global interrupt
  /// enable is clear; carrying the replaced kernel's vector across the jump
  /// would let memory the handoff has released decide execution again. `sie`
  /// is the supervisor interrupt-enable file: although the trampoline masks
  /// interrupts architecturally, its nonzero bits are still the old kernel's
  /// policy over which pending interrupt becomes deliverable first. `sip` is
  /// deliberately outside the contract because pending status records what a
  /// device or timer has already signalled; device quiesce owns the source,
  /// and with `sie` zero no pending bit alone can transfer control. Zero is
  /// fail-closed rather than a vector the entered kernel uses: it publishes
  /// its own trap composition before exceptions can be meaningful.
  public static func rv64TrapControlNeutral(stvec: UInt64, sie: UInt64) -> Bool {
    stvec == 0 && sie == 0
  }

  /// rv64: whether user counter access control is neutral.
  ///
  /// `scounteren` must be exactly zero. Its bits grant lower privilege levels
  /// access to the time, cycle and instruction counters and are therefore
  /// counter policy of the kernel being replaced, distinct from the hypervisor
  /// counter-enable word already proven by `rv64HypervisorControlNeutral`.
  /// Zero is fail closed until the entered kernel publishes its own grant.
  public static func rv64CounterAccessNeutral(scounteren: UInt64) -> Bool {
    scounteren == 0
  }

  /// rv64: whether retired-instruction evidence shows the copied trampoline's
  /// predictor overwrite ran before the entered kernel.
  ///
  /// RISC-V has no predictor-barrier instruction and no persistent control
  /// register the entered kernel can read back. The architectural evidence is
  /// therefore behavioral: QEMU's `instret` counter is sampled immediately
  /// before the jump and at the entered kernel's first instruction.
  /// `copiedInstructions` is the exact number of four-byte instructions in
  /// `[tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end)`, so
  /// this predicate does not restate the trampoline's size.
  /// `branchHistoryIterations` and `returnStackDepth` are the overwrite depths
  /// assembled into that same trampoline, supplied by the probe from the
  /// trampoline's own assembly-time constants rather than duplicated here.
  ///
  /// The static stream contains one iteration of each overwrite loop and one
  /// unreachable return landing pad. Every dynamic iteration retires its jump
  /// or call, decrement and loop branch. Relative to the static count, the
  /// branch-history loop therefore adds `3 * (branchHistoryIterations - 1)`;
  /// the return loop executes `3 * returnStackDepth` instructions while its
  /// four static instructions include the never-executed landing pad. For the
  /// trampoline's two nonzero loops the dynamic count is consequently the
  /// copied count plus `3 * (branchHistoryIterations + returnStackDepth) - 7`.
  /// `retiredInstructions` is the number retired by the copied trampoline
  /// itself. The probe derives it from the counter delta by subtracting its
  /// fixed five transfer instructions (the post-sample store and jump into
  /// the copy, the two-instruction `lla` at entry and the store preserving
  /// t1 before the counter sample uses it), so even one missing overwrite
  /// iteration changes the evidence and fails.
  ///
  /// This is not a predictor-state predicate: no RISC-V architecture exposes
  /// that state. It is the strongest machine evidence available on the
  /// reference implementation and is paired with the train's model admission,
  /// which refuses implementations whose indirect-target prediction cannot be
  /// overwritten.
  public static func rv64PredictionOverwriteObserved(
    retiredInstructions: UInt64, copiedInstructions: UInt64,
    branchHistoryIterations: UInt16, returnStackDepth: UInt16
  ) -> Bool {
    guard branchHistoryIterations != 0, returnStackDepth != 0 else { return false }
    let branchExtra = 3 * (UInt64(branchHistoryIterations) - 1)
    guard copiedInstructions <= UInt64.max - branchExtra else { return false }
    var expected = copiedInstructions + branchExtra
    let returnExecuted = 3 * UInt64(returnStackDepth)
    if returnExecuted >= 4 {
      let returnExtra = returnExecuted - 4
      guard expected <= UInt64.max - returnExtra else { return false }
      expected += returnExtra
    } else {
      let unreachableExcess = 4 - returnExecuted
      guard expected >= unreachableExcess else { return false }
      expected -= unreachableExcess
    }
    return retiredInstructions == expected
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
  /// no `htvec`: hypervisor-host traps use `stvec`, whose fail-closed
  /// neutrality is proven separately by `rv64TrapControlNeutral`.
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
