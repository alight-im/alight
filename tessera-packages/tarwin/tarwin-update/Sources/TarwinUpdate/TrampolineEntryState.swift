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
  /// `gcscre0EL1` are the live host and stopped-user GCS controls when
  /// ID_AA64PFR1_EL1.GCS is implemented, and zero when it is not; they must
  /// be exactly zero, since even one enable or locked bit would make the
  /// first calls of the new kernel use guarded-control-stack state owned by
  /// the old kernel. The dormant non-host control is deliberately separate:
  /// `aarch64DormantGCSControlNeutral` proves the EL12 bank that neither of
  /// these two encodings can reach in Tarwin's VHE host regime.
  public static func aarch64Neutral(
    sctlrEL2: UInt64, pan: UInt64, tco: UInt64, gcscrEL2: UInt64, gcscre0EL1: UInt64
  ) -> Bool {
    let controls: UInt64 = 1 | 4 | (1 << 10) | (1 << 26) | (1 << 27) | (1 << 30) | (1 << 31)
      | (1 << 35) | (1 << 36) | (0x3f << 38) | (1 << 57)
    return sctlrEL2 & controls == 0 && pan == 0 && tco == 0 && gcscrEL2 == 0 && gcscre0EL1 == 0
  }

  /// aarch64: whether inherited user-access-override state is neutral.
  ///
  /// `uao` is the raw PSTATE.UAO sample at the entered kernel's first
  /// instruction where ID_AA64MMFR2_EL1.UAO enumerates FEAT_UAO, and exact
  /// zero padding where the feature is absent. Either way the word must be
  /// exactly zero. UAO decides whether the unprivileged LDTR/STTR forms
  /// execute with unprivileged or privileged permission. A nonzero inherited
  /// value therefore changes the meaning of the same user-copy instructions
  /// whose PAN boundary section 6.7 owns: clearing PAN alone would still let
  /// those forms reach memory under the replaced kernel's access
  /// interpretation. Zero is the exact boot boundary until the entered
  /// kernel publishes user access through the permissions its own
  /// composition proves.
  public static func aarch64UserAccessOverrideNeutral(uao: UInt64) -> Bool {
    uao == 0
  }

  /// aarch64: whether inherited data-independent-timing state is neutral.
  ///
  /// `dit` is the raw PSTATE.DIT sample at the entered kernel's first
  /// instruction where ID_AA64PFR0_EL1.DIT enumerates FEAT_DIT, and exact
  /// zero padding where the feature is absent. Either way the word must be
  /// exactly zero. DIT is current thread execution policy: with it set the
  /// machine constrains instruction timing for code the entered kernel has
  /// not yet classified or placed under its own constant-time composition.
  /// A stopped user thread or kernel fast path may have selected it, but no
  /// such thread survives replacement. Zero is the architectural default
  /// boundary until the entered kernel publishes its own thread and
  /// execution-policy state.
  public static func aarch64DataIndependentTimingNeutral(dit: UInt64) -> Bool {
    dit == 0
  }

  /// aarch64: whether inherited guarded-control-stack pointer state is
  /// neutral.
  ///
  /// `gcsprEL2` is the EL2 guarded-control-stack pointer, `gcsprEL1` the
  /// dormant non-host kernel-half pointer and `gcsprEL0` the lower-exception
  /// pointer at the entered kernel's first instruction where FEAT_GCS is
  /// implemented; each is zero padding where the feature is absent. All three
  /// implemented words must be exactly zero. Closing the live host, dormant
  /// non-host and stopped-user controls makes the pointers inert, but does
  /// not erase the memory cursors themselves: a later enable would otherwise
  /// resume pushing, popping or
  /// comparing control-flow entries at addresses chosen by the kernel being
  /// replaced. The dormant EL1 word is machine composition exactly like the
  /// dormant non-host counter control of the same regime and is sampled
  /// through its EL12 alias because VHE redirects the plain EL1 encoding in
  /// the host. The stopped user thread's EL0 pointer is residue of that
  /// thread rather than initial state of the entered system. EL3 is outside
  /// this handoff because its monitor state is not writable by the EL2 kernel
  /// being replaced. Zero is the fail-closed handoff rather than a fabricated
  /// valid stack; the entered kernel publishes its own kernel and exception
  /// control-stack storage before enabling the mechanism.
  public static func aarch64GCSPointerNeutral(
    gcsprEL2: UInt64, gcsprEL1: UInt64, gcsprEL0: UInt64
  ) -> Bool {
    gcsprEL2 == 0 && gcsprEL1 == 0 && gcsprEL0 == 0
  }

  /// aarch64: whether inherited dormant non-host guarded-control-stack
  /// control is neutral.
  ///
  /// `gcscrEL12` is the non-host kernel-half GCS control reached through its
  /// EL12 alias at the entered kernel's first instruction where FEAT_GCS is
  /// implemented, and zero padding where the feature is absent. It must be
  /// exactly zero. In Tarwin's EL2&0 host regime the plain GCSCR_EL1 encoding
  /// redirects to the live host GCSCR_EL2 bank, so the EL12 alias is the only
  /// architectural access to the dormant half. Closing GCSCR_EL2 and
  /// GCSCRE0_EL1 does not erase this lower-machine control: enable, lock and
  /// trap policy left in it become live again with a later lower-machine
  /// publication. Zero is the fail-closed boundary until the entered kernel
  /// publishes its own control-stack composition.
  public static func aarch64DormantGCSControlNeutral(gcscrEL12: UInt64) -> Bool {
    gcscrEL12 == 0
  }

  /// aarch64: whether inherited stack-selection and lower-exception stack
  /// ownership is neutral.
  ///
  /// `spSel` is the raw PSTATE.SPSel sample at the entered kernel's first
  /// instruction and must be exactly one: in Tarwin's EL2 host regime the
  /// executing kernel uses its dedicated SP_EL2 bank. Zero means the current
  /// `sp` encoding instead aliases SP_EL0, changing the meaning of every
  /// entry stack access before the entered kernel can publish its own
  /// composition. `spEL1` is the dormant non-host kernel stack pointer and
  /// `spEL0` the stopped user thread's stack cursor at the same boundary;
  /// both must be exactly zero. Neither is part of the final
  /// integer-register sweep: with SPSel one, an ordinary `sp` access reaches
  /// only SP_EL2 and cannot erase either dormant lower bank. The live host
  /// SP_EL2 cursor is already covered by the non-argument integer-register
  /// residue proof. Zero in the lower banks is no inherited machine or thread
  /// memory ownership; the entered kernel installs each cursor only for a
  /// lower machine, thread and stack it owns.
  public static func aarch64StackOwnershipNeutral(spSel: UInt64, spEL1: UInt64, spEL0: UInt64) -> Bool {
    spSel == 1 && spEL1 == 0 && spEL0 == 0
  }

  /// aarch64: whether inherited thread-identity register state is neutral.
  ///
  /// `tpidrEL1` is the host kernel's thread-identity word in Tarwin's fixed
  /// virtualized-host regime, `tpidrEL2` the hypervisor identity word of the
  /// same machine, and `tpidrEL0` and `tpidrroEL0` the stopped user thread's
  /// writable and read-only identity words at the entered kernel's first
  /// instruction. `tpidr2EL0` is the SME lazy-ZA identity word where
  /// ID_AA64PFR1_EL1.SME is implemented, and zero padding where the feature
  /// is absent. The first four registers are architectural on every admitted
  /// aarch64 machine. Every word must be exactly zero. The host kernel relies
  /// on TPIDR_EL1 as its per-CPU memory base, while the EL2 word is
  /// hypervisor composition the machine preserves across power transitions
  /// and exposes to nested virtualization. Thread-identity registers are not
  /// part of VHE's EL1 redirection, so the plain TPIDR_EL1 encoding is the
  /// live host word rather than an alias of TPIDR_EL2. The lower-exception
  /// words can continue to name thread-local or lazy-vector memory whose
  /// ownership ended with the machine being replaced. Zero is inert handoff
  /// state: the entered kernel publishes its own per-CPU base and each new
  /// thread's identity rather than inheriting either half of the old system.
  public static func aarch64ThreadIdentityNeutral(
    tpidrEL2: UInt64, tpidrEL1: UInt64, tpidrEL0: UInt64, tpidrroEL0: UInt64,
    tpidr2EL0: UInt64
  ) -> Bool {
    tpidrEL2 == 0 && tpidrEL1 == 0 && tpidrEL0 == 0 && tpidrroEL0 == 0 && tpidr2EL0 == 0
  }

  /// aarch64: whether inherited context-identifier state is neutral.
  ///
  /// `contextidrEL2` is the live host context identifier in Tarwin's VHE
  /// regime and `contextidrEL12` the dormant non-host register at the entered
  /// kernel's first instruction. Both are architectural in the admitted VHE
  /// profile and both must be exactly zero. The identifier is independent of
  /// the ASID fields in the erased TTBR pair: it names process/context
  /// composition visible to trace and debug context matching, so no
  /// half of the replaced system's identity may survive the handoff.
  public static func aarch64ContextIdentityNeutral(
    contextidrEL2: UInt64, contextidrEL12: UInt64
  ) -> Bool {
    contextidrEL2 == 0 && contextidrEL12 == 0
  }

  /// aarch64: whether inherited software context-number state is neutral.
  ///
  /// `scxtnumEL2` is the live host software context number in Tarwin's VHE
  /// regime, `scxtnumEL12` the dormant non-host kernel-half register and
  /// `scxtnumEL0` the stopped user thread's register at the entered kernel's
  /// first instruction where FEAT_CSV2_2 or later is implemented; each is
  /// zero padding where the feature is absent. All three implemented words
  /// must be exactly zero. These registers are not process identifiers in
  /// CONTEXTIDR or ASIDs in the TTBR pair: they are explicit context numbers
  /// supplied to the architecture's speculation-control mechanism. A
  /// surviving nonzero number would let prediction-isolation evidence of the
  /// replaced machine answer for the entered kernel before that kernel has
  /// published its own process composition. In the EL2&0 host regime the
  /// plain EL1 encoding redirects to the live host EL2 register, so the
  /// dormant lower-machine half is reached through its EL12 alias. Zero is
  /// the inert handoff: no context is distinguished until the entered kernel
  /// deliberately publishes one.
  public static func aarch64SoftwareContextNumberNeutral(
    scxtnumEL2: UInt64, scxtnumEL12: UInt64, scxtnumEL0: UInt64
  ) -> Bool {
    scxtnumEL2 == 0 && scxtnumEL12 == 0 && scxtnumEL0 == 0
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

  /// aarch64: whether inherited host stage-one translation composition is
  /// neutral.
  ///
  /// The five samples are the two translation-table base registers, the
  /// translation-control register and the mandatory primary and auxiliary
  /// memory-attribute indirection registers of the fixed EL2&0 host regime at
  /// the entered kernel's first instruction. All five must be exactly zero.
  /// SCTLR_EL2.M being clear does
  /// not make these words neutral: the table roots, ASIDs, input-size,
  /// granule, cacheability, shareability, tagged-pointer, hardware-update and
  /// memory-attribute policy they encode become live again when the entered
  /// kernel next enables stage-one translation. That kernel composes the
  /// complete TCR/MAIR/AMAIR/TTBR tuple from machine-wide evidence before its first
  /// translation write; no part of the replaced kernel's tuple is therefore
  /// tarboot-equivalent handoff state. Zero is fail closed while translation
  /// is off rather than a useful translation configuration. The admitted
  /// aarch64 profile always has EL2/VHE, so both TTBR registers are
  /// architectural rather than optional padding. The trampoline writes zero
  /// only after disabling stage-one translation and re-establishing the exact
  /// host regime, because rewriting live translation-control state would be
  /// an architectural break-before-make violation.
  public static func aarch64HostTranslationControlNeutral(
    ttbr0EL2: UInt64, ttbr1EL2: UInt64, tcrEL2: UInt64, mairEL2: UInt64, amairEL2: UInt64
  ) -> Bool {
    ttbr0EL2 == 0 && ttbr1EL2 == 0 && tcrEL2 == 0 && mairEL2 == 0 && amairEL2 == 0
  }

  /// aarch64: whether inherited dormant non-host system-control translation
  /// state is neutral.
  ///
  /// `sctlrEL12` is the non-host system-control register reached through its
  /// EL12 alias at the entered kernel's first instruction. M (bit 0) and C
  /// (bit 2) must both be clear. M is the lower machine's stage-one
  /// translation enable and C its data-cache enable; neither is initial state
  /// of the replacement kernel merely because no lower machine is running at
  /// the handoff. Clearing them is also the architectural shutdown edge
  /// before the trampoline rewrites the dormant TCR/TTBR/MAIR tuple. Other
  /// fields are deliberately preserved by the trampoline rather than treated
  /// as exact-zero state because SCTLR contains RES1, feature-dependent and
  /// independent policy positions outside this narrow translation-shutdown
  /// contract.
  public static func aarch64DormantSystemControlNeutral(sctlrEL12: UInt64) -> Bool {
    sctlrEL12 & ((1 << 0) | (1 << 2)) == 0
  }

  /// aarch64: whether inherited dormant non-host stage-one translation
  /// composition is neutral.
  ///
  /// The five samples are the two translation-table base registers, the
  /// translation-control register and the mandatory primary and auxiliary
  /// memory-attribute indirection registers of the non-host regime, reached
  /// through their EL12 aliases at the entered kernel's first instruction.
  /// All five must be exactly zero. These registers are not made initial
  /// machine state merely because no lower machine is running when the new
  /// kernel enters: table roots, ASIDs, input geometry, walk policy and
  /// memory-attribute meanings are composition of the kernel being replaced
  /// and become live again with a later lower-machine publication. In
  /// Tarwin's VHE host regime the plain EL1 encodings redirect to host state,
  /// so the trampoline and the evidence path must use the architectural EL12
  /// aliases. Zero is fail closed rather than a useful translation
  /// configuration; the next lower machine's complete tuple is published
  /// only by composition the entered kernel owns.
  public static func aarch64DormantTranslationControlNeutral(
    ttbr0EL12: UInt64, ttbr1EL12: UInt64, tcrEL12: UInt64, mairEL12: UInt64,
    amairEL12: UInt64
  ) -> Bool {
    ttbr0EL12 == 0 && ttbr1EL12 == 0 && tcrEL12 == 0 && mairEL12 == 0 && amairEL12 == 0
  }

  /// aarch64: whether inherited memory-tag fault status is neutral.
  ///
  /// `tfsrEL2` is the live host sticky asynchronous tag-fault status in
  /// Tarwin's VHE regime, `tfsrEL12` the dormant non-host half and
  /// `tfsre0EL1` the stopped user thread's sticky asynchronous fault status
  /// at the entered kernel's first instruction. All three are zero padding
  /// where ID_AA64PFR1_EL1.MTE is absent or reports only the EL0 instruction
  /// subset; with full memory tagging (FEAT_MTE2 or later) they must be
  /// exactly zero. Closing the TCF control fields does not retract a sticky
  /// fault already recorded in the old machine, so the trampoline
  /// synchronizes indirect fault writes after closing host checking and
  /// then writes all three architectural words zero. TFSRE0_EL1 has no EL2
  /// or EL12 counterpart: it is the direct user-exception-level
  /// file rather than a VHE-redirected register.
  public static func aarch64TagFaultStatusNeutral(
    tfsrEL2: UInt64, tfsrEL12: UInt64, tfsre0EL1: UInt64
  ) -> Bool {
    tfsrEL2 == 0 && tfsrEL12 == 0 && tfsre0EL1 == 0
  }

  /// aarch64: whether inherited memory-tag generation control is neutral.
  ///
  /// `rgsrEL1` is the random-tag-generation seed register and `gcrEL1` the
  /// tag-generation policy register at the entered kernel's first
  /// instruction. Both are zero padding where ID_AA64PFR1_EL1.MTE is absent
  /// or reports only the EL0 instruction subset; with full memory tagging
  /// (FEAT_MTE2 or later) both must be exactly zero. They have no EL2 or
  /// EL12 counterparts, so this one architectural file on each processor is
  /// shared by the live host and dormant non-host regimes rather than
  /// duplicated as the TFSR file is. Closing the TCF control fields does not
  /// erase how allocation tags will be generated when checking or tag
  /// manipulation is republished:
  /// a surviving seed continues the replaced kernel's generator sequence and
  /// a surviving exclusion or randomness policy decides which tags the next
  /// machine composition can produce. Zero is no published generation
  /// composition, not a useful generator state; the entered kernel programs
  /// a nonzero seed and its validated policy before the first allocation-tag
  /// generation it owns.
  public static func aarch64TagGenerationControlNeutral(
    rgsrEL1: UInt64, gcrEL1: UInt64
  ) -> Bool {
    rgsrEL1 == 0 && gcrEL1 == 0
  }

  /// aarch64: whether inherited optional extended translation composition is
  /// neutral.
  ///
  /// The six samples are TCR2_EL2, the two stage-one permission-indirection
  /// registers, the stage-two permission-indirection register and the
  /// kernel/user permission-overlay registers at the entered kernel's
  /// first instruction. A sample is zero padding where the feature that makes
  /// its register architectural is absent; where the register exists it must
  /// have been written exactly zero. TCR2's zero value closes permission
  /// indirection, permission overlays and later extension controls together.
  /// Zero PIR/PIRE0, S2PIR and POR values are fail-closed policy rather than a useful
  /// process or kernel configuration: ordinary memory's index zero cannot be
  /// unrestricted until the entered kernel deliberately publishes its own
  /// complete permission composition before enabling the mechanism. POR_EL0
  /// belongs to this boundary even though it is user-writable: the thread that
  /// owned it did not survive the kernel replacement, so its overlay policy is
  /// residue of the old system rather than initial state of the next one.
  public static func aarch64ExtendedTranslationControlNeutral(
    tcr2EL2: UInt64, pirEL2: UInt64, pire0EL2: UInt64, s2pirEL2: UInt64,
    porEL2: UInt64, porEL0: UInt64
  ) -> Bool {
    tcr2EL2 == 0 && pirEL2 == 0 && pire0EL2 == 0 && s2pirEL2 == 0 && porEL2 == 0 && porEL0 == 0
  }

  /// aarch64: whether inherited stage-two permission-overlay composition is
  /// neutral.
  ///
  /// `s2porEL1` is S2POR_EL1 sampled at the entered kernel's first
  /// instruction where FEAT_S2POE is implemented. It must be exactly zero.
  /// The register has no EL2 counterpart, so the host regime never consults
  /// it while EL2&0 translation has no stage two; a surviving word is the
  /// stopped non-host machine's overlay policy and becomes live again with a
  /// later virtual machine's stage-two publication. Zero is the same
  /// fail-closed policy as the stage-one overlay registers. A machine without
  /// the feature supplies zero padding because the register cannot
  /// architecturally exist there.
  public static func aarch64Stage2OverlayNeutral(s2porEL1: UInt64) -> Bool {
    s2porEL1 == 0
  }

  /// aarch64: whether inherited extended memory-attribute composition is
  /// neutral.
  ///
  /// MAIR2/AMAIR2 exist where FEAT_AIE is implemented and extend the
  /// attribute-index space of the primary MAIR/AMAIR pair in both the live
  /// host (`mair2EL2`, `amair2EL2`) and dormant non-host (`mair2EL12`,
  /// `amair2EL12`) banks. All four must be exactly zero. Zero is the
  /// fail-closed all-device composition rather than a useful attribute table;
  /// the entered kernel publishes its own extended attributes before enabling
  /// any TCR2 control that can consult them. A machine without FEAT_AIE
  /// supplies zero padding because the registers cannot architecturally
  /// exist there. AMAIR2 remains implementation-writeable in the same way as
  /// AMAIR while its exact-zero handoff stays mandatory.
  public static func aarch64ExtendedMemoryAttributeNeutral(
    mair2EL2: UInt64, amair2EL2: UInt64, mair2EL12: UInt64, amair2EL12: UInt64
  ) -> Bool {
    mair2EL2 == 0 && amair2EL2 == 0 && mair2EL12 == 0 && amair2EL12 == 0
  }

  /// aarch64: whether inherited dormant non-host extended stage-one
  /// translation policy is neutral.
  ///
  /// The four samples are TCR2, the two permission-indirection registers and
  /// the kernel permission-overlay register of the non-host regime, reached
  /// through their EL12 aliases at the entered kernel's first instruction. A
  /// sample is zero padding where the feature that makes its register
  /// architectural is absent; where it exists it must be exactly zero. Zero
  /// TCR2 closes permission indirection, overlays and later extension
  /// controls together, while zero indirection and overlay policy is fail
  /// closed rather than the unrestricted index-zero value. These words are
  /// not initial machine state merely because no lower machine is running:
  /// they are the replaced kernel's memory-permission composition and become
  /// live again with a later lower-machine publication. POR_EL0 is covered
  /// by the live/stopped-user extended translation predicate because the
  /// thread that owned it did not survive kernel replacement; this predicate
  /// owns the non-host kernel half. Stage-two overlay state remains separate
  /// hypervisor composition rather than part of this stage-one tuple.
  public static func aarch64DormantExtendedTranslationControlNeutral(
    tcr2EL12: UInt64, pirEL12: UInt64, pire0EL12: UInt64, porEL12: UInt64
  ) -> Bool {
    tcr2EL12 == 0 && pirEL12 == 0 && pire0EL12 == 0 && porEL12 == 0
  }

  /// aarch64: whether inherited extended system-control state is neutral.
  ///
  /// `sctlr2EL2` is the live host extended system-control register and
  /// `sctlr2EL12` the dormant non-host half, reached through its EL12 alias,
  /// each sampled at the entered kernel's first instruction where
  /// ID_AA64MMFR3_EL1.SCTLRX enumerates FEAT_SCTLR2, and zero padding where
  /// the feature is absent. Both implemented words must be exactly zero.
  /// Every defined SCTLR2 field is an enable or trap-policy control of the
  /// machine being replaced: the error-exception enables and their masking
  /// control decide how error evidence of the replacement machine is raised,
  /// masked and delivered, the pointer-authentication mask enables decide
  /// whether authored state can be masked at comparison, and the remaining
  /// extension enables decide whether later architectural mechanisms are
  /// live for the executing machine at all. None of that is initial machine
  /// state: a nonzero word in either bank is the replaced kernel's execution
  /// policy, and the dormant half becomes live again with a later
  /// lower-machine publication even though no lower machine executes at the
  /// handoff. In Tarwin's VHE host regime the plain SCTLR2_EL1 encoding
  /// redirects to the live host bank, so the EL12 alias is the only
  /// architectural access to the dormant half. Zero is the fail closed
  /// boundary: the entered kernel publishes its own execution-control
  /// composition before any of these mechanisms can deliver, compare or trap
  /// on its behalf.
  public static func aarch64ExtendedSystemControlNeutral(
    sctlr2EL2: UInt64, sctlr2EL12: UInt64
  ) -> Bool {
    sctlr2EL2 == 0 && sctlr2EL12 == 0
  }

  /// aarch64: whether inherited Statistical Profiling Extension composition
  /// is neutral.
  ///
  /// The samples are PMSCR_EL2, the dormant non-host PMSCR_EL12,
  /// PMSICR_EL1, PMSIRR_EL1, PMSFCR_EL1, PMSEVFR_EL1,
  /// PMSLATFR_EL1, PMSNEVFR_EL1, PMSDSFR_EL1, PMBLIMITR_EL1,
  /// PMBPTR_EL1 and PMBSR_EL1 at the entered kernel's first
  /// instruction, or zero padding when ID_AA64DFR0_EL1.PMSVer says the
  /// extension is absent. The control, count, interval, filter and latency
  /// words and both buffer composition words must be exactly zero. In
  /// Tarwin's VHE host regime the plain PMSCR_EL1 encoding redirects to the
  /// live host bank, so the dormant non-host control is visible only through
  /// its EL12 alias. The count, interval, filter and buffer registers are
  /// unbanked architectural composition rather than redirected host state.
  /// PMSNEVFR and PMSDSFR are zero padding where PMSIDR_EL1 does not
  /// enumerate their extended-event or data-source filtering features.
  /// PMBSR is different: it contains sticky buffer-management state rather
  /// than composition, so the sticky event, external-abort, service,
  /// collision, data-loss and syndrome state must all be clear. The
  /// trampoline disables live host profiling and erases the dormant control
  /// while translation is still on, context-synchronizes that disable,
  /// drains records with the architectural PSB/DSB sequence, then erases the
  /// buffer pointer and write status.
  /// Without that ordering a sampling engine of the replaced kernel could
  /// continue writing profiling records into memory the handoff has released,
  /// or leave PMBIRQ service state pending for an interrupt the entered
  /// kernel has not yet programmed.
  public static func aarch64StatisticalProfilingNeutral(
    pmscrEL2: UInt64, pmscrEL12: UInt64, pmsicrEL1: UInt64, pmsirrEL1: UInt64,
    pmsfcrEL1: UInt64, pmsevfrEL1: UInt64, pmslatfrEL1: UInt64,
    pmsnevfrEL1: UInt64, pmsdsfrEL1: UInt64, pmblimitrEL1: UInt64,
    pmbptrEL1: UInt64, pmbsrEL1: UInt64
  ) -> Bool {
    return pmscrEL2 == 0 && pmscrEL12 == 0 && pmsicrEL1 == 0 && pmsirrEL1 == 0
      && pmsfcrEL1 == 0 && pmsevfrEL1 == 0 && pmslatfrEL1 == 0 && pmsnevfrEL1 == 0
      && pmsdsfrEL1 == 0 && pmblimitrEL1 == 0 && pmbptrEL1 == 0
      && pmbsrEL1 & 0xffff_ffff == 0
  }

  /// aarch64: whether inherited trace-filter control is neutral.
  ///
  /// `trfcrEL2` is the live host trace-filter register in Tarwin's VHE
  /// regime and `trfcrEL12` the dormant non-host half at the entered kernel's
  /// first instruction. Each is zero padding where ID_AA64DFR0_EL1.TraceFilt
  /// says the feature is absent; where present both words must be exactly
  /// zero. Trace filtering decides whether host or lower-exception execution
  /// is attributed, timestamped and traced independently of whether a TRBE
  /// memory sink survives, so no part of the replaced kernel's execution-
  /// history composition may cross the handoff.
  public static func aarch64TraceFilterNeutral(
    trfcrEL2: UInt64, trfcrEL12: UInt64
  ) -> Bool {
    trfcrEL2 == 0 && trfcrEL12 == 0
  }

  /// aarch64: whether inherited Embedded Trace Buffer state is neutral.
  ///
  /// `trbeEvidence` is nonzero exactly when machine-wide evidence enumerates
  /// the trace-buffer mechanism. Without it every sample is architectural
  /// zero padding. With it the limit/enable, write pointer, base,
  /// memory-attribute and trigger words must be exactly zero, and TRBSR's
  /// writable architectural state in bits [55:0] must be zero. `trbmpamEL1`
  /// is zero padding where TRBIDR_EL1.MPAM says the register does not exist;
  /// otherwise it too is exactly zero. The closed buffer is not enough by
  /// itself: the pointer ring is the memory identity of the kernel being
  /// replaced and dormant trigger/attribute composition would become live if
  /// a partial later trace composition reopened the mechanism. The
  /// trampoline closes the buffer while translation is live, synchronizes
  /// that close, drains accepted trace with TSB CSYNC and DSB NSH, and only
  /// then erases the composition.
  public static func aarch64TraceBufferNeutral(
    trblimitrEL1: UInt64, trbptrEL1: UInt64, trbbaserEL1: UInt64,
    trbsrEL1: UInt64, trbmarEL1: UInt64, trbtrgEL1: UInt64,
    trbmpamEL1: UInt64, trbeEvidence: UInt64
  ) -> Bool {
    guard trbeEvidence != 0 else {
      return trblimitrEL1 == 0 && trbptrEL1 == 0 && trbbaserEL1 == 0 && trbsrEL1 == 0
        && trbmarEL1 == 0 && trbtrgEL1 == 0 && trbmpamEL1 == 0
    }
    return trblimitrEL1 == 0 && trbptrEL1 == 0 && trbbaserEL1 == 0
      && trbsrEL1 & ((1 << 56) - 1) == 0 && trbmarEL1 == 0 && trbtrgEL1 == 0
      && trbmpamEL1 == 0
  }

  /// aarch64: whether inherited Branch Record Buffer Extension control is
  /// neutral.
  ///
  /// `brbcrEL2` is the host recording control and `brbcrEL12` the dormant
  /// non-host control in the fixed EL2&0 regime; `brbfcrEL1` is the buffer's
  /// filter/bank/pause control and `brbtsEL1` its timestamp composition.
  /// `brbeEvidence` is nonzero exactly when machine-wide evidence enumerates
  /// FEAT_BRBE. Without the feature all samples are zero padding. With it the
  /// two BRBCR words and BRBTS must be exactly zero, while BRBFCR must be
  /// exactly PAUSED (bit 7) with no filter or bank residue. PAUSED is
  /// deliberately nonzero fail-closed state: a later partial composition
  /// which enables a privilege in BRBCR before publishing its complete filter
  /// composition still cannot resume recording. The trampoline additionally
  /// executes the architectural BRB IALL invalidation behind explicit
  /// synchronization, so branch source/target/info records of the replaced
  /// kernel cannot be read back as execution history by the entered kernel.
  public static func aarch64BranchRecordControlNeutral(
    brbcrEL2: UInt64, brbcrEL12: UInt64, brbfcrEL1: UInt64, brbtsEL1: UInt64,
    brbeEvidence: UInt64
  ) -> Bool {
    guard brbeEvidence != 0 else {
      return brbcrEL2 == 0 && brbcrEL12 == 0 && brbfcrEL1 == 0 && brbtsEL1 == 0
    }
    return brbcrEL2 == 0 && brbcrEL12 == 0 && brbfcrEL1 == 1 << 7 && brbtsEL1 == 0
  }

  /// aarch64: whether inherited scalable-vector mode and length control is
  /// neutral.
  ///
  /// `svcr` is the architectural SM/ZA sample at the entered kernel's first
  /// instruction where SME is implemented, and zero where it is not. It must
  /// be exactly zero: streaming mode changes the meaning of the vector lane
  /// and active ZA storage is per-lane matrix composition of the kernel being
  /// replaced, not part of tarboot's handoff. `zcrEL2` and `smcrEL2` are the
  /// host vector-length controls where SVE and SME are implemented, while
  /// `zcrEL12` and `smcrEL12` are the dormant non-host halves reached through
  /// their EL12 aliases; absent mechanisms contribute zero padding. Their
  /// four-bit LEN fields must be zero, the 128-bit minimum on which the
  /// entered kernel's ordinary vector baseline is composed. Upper
  /// implementation-defined bits are outside the contract: Tarwin's vector
  /// composition preserves them rather than inventing reset state.
  ///
  /// SMCR's two architectural streaming controls are exact rather than all
  /// zero in both banks. FA64 (bit 31) must be clear because Tarwin's
  /// streaming-state image has no FFR component. EZT0 (bit 30) must be
  /// present exactly when `sme2Evidence` is nonzero, which the caller derives
  /// from machine-wide FEAT_SME2 admission rather than trusting the replaced
  /// kernel. A machine with no SME2 has no ZT0 state to expose; a machine
  /// admitted for SME2 must not lose that part of its documented vector
  /// composition because of a soft reboot. The dormant halves are not initial
  /// state merely because no lower machine is running at the handoff: their
  /// lengths and streaming controls become live again with a later lower-
  /// machine publication. The trampoline opens vector access on the executing
  /// lane to erase the scalable data lanes and write this control state,
  /// then returns CPTR_EL2 and CPACR_EL1 to the exact ordinary-floating-point
  /// baseline proven by `aarch64HostControlNeutral`.
  public static func aarch64ScalableVectorControlNeutral(
    svcr: UInt64, zcrEL2: UInt64, zcrEL12: UInt64,
    smcrEL2: UInt64, smcrEL12: UInt64, sme2Evidence: UInt64
  ) -> Bool {
    let lengthMask: UInt64 = 0xf
    let ezt0: UInt64 = 1 << 30
    let fa64: UInt64 = 1 << 31
    guard svcr == 0, zcrEL2 & lengthMask == 0, zcrEL12 & lengthMask == 0,
      smcrEL2 & (lengthMask | fa64) == 0, smcrEL12 & (lengthMask | fa64) == 0
    else { return false }
    return (smcrEL2 & ezt0 != 0) == (sme2Evidence != 0)
      && (smcrEL12 & ezt0 != 0) == (sme2Evidence != 0)
  }

  /// aarch64: whether inherited ordinary floating-point/vector lane state is
  /// neutral.
  ///
  /// `vectorOrLow` and `vectorOrHigh` are the low and high words of the
  /// entered kernel's OR reduction of q0 through q31 at its first
  /// instruction, while `fpcr` and `fpsr` are the floating-point control and
  /// sticky status registers at the same boundary. All four words must be
  /// exactly zero. The OR reduction is exact because bitwise OR cannot
  /// cancel a surviving bit: any nonzero byte in any architectural 128-bit
  /// vector register leaves a nonzero bit in one reduction word. FPCR is
  /// rounding, flush-to-zero and exception-trap policy of the stopped lane;
  /// FPSR is cumulative exception evidence. Neither is covered by restoring
  /// CPTR/CPACR access control, and no thread of the replaced machine
  /// survives whose data or policy the lane could still belong to. Zero is
  /// both the architectural reset meaning of the control/status pair and
  /// the data-erasure boundary a new kernel composes its first thread from.
  public static func aarch64OrdinaryVectorStateNeutral(
    vectorOrLow: UInt64, vectorOrHigh: UInt64, fpcr: UInt64, fpsr: UInt64
  ) -> Bool {
    vectorOrLow == 0 && vectorOrHigh == 0 && fpcr == 0 && fpsr == 0
  }

  /// aarch64: whether inherited scalable-vector and matrix lane state is
  /// neutral.
  ///
  /// Each word is an OR reduction of a complete architectural lane sampled
  /// at the implementation's effective maximum vector length. `zOr` and
  /// `predicateOr` cover non-streaming z0...z31 and p0...p15, `ffrOr` the
  /// non-streaming First Fault Register, and `streamingZOr` with
  /// `streamingPredicateOr` the streaming-mode z/p lane. `zaOr` covers every
  /// implemented byte of the SME matrix and `zt0Or` the fixed 64-byte SME2
  /// lookup table. Every represented word must be exactly zero: bitwise OR
  /// cannot cancel a surviving bit, and the maximum-length sample means a
  /// short handoff LEN cannot hide upper implemented bytes. Machines without
  /// SVE, SME or SME2 supply zero padding for the corresponding reductions
  /// because those architectural lanes do not exist.
  ///
  /// This is data erasure rather than the mode/length control proven by
  /// `aarch64ScalableVectorControlNeutral`. Closing vector traps or restoring
  /// a 128-bit length does not erase bytes which become architectural again
  /// when the entered kernel publishes a wider vector composition. Matrix
  /// and lookup-table bytes are likewise lane data whose ownership ended
  /// with the replaced machine, independent of the mode controls that make
  /// them reachable.
  public static func aarch64ScalableVectorStateNeutral(
    zOr: UInt64, predicateOr: UInt64, ffrOr: UInt64,
    streamingZOr: UInt64, streamingPredicateOr: UInt64,
    zaOr: UInt64, zt0Or: UInt64
  ) -> Bool {
    zOr == 0 && predicateOr == 0 && ffrOr == 0 && streamingZOr == 0
      && streamingPredicateOr == 0 && zaOr == 0 && zt0Or == 0
  }

  /// aarch64: whether inherited hypervisor translation and auxiliary trap
  /// control is neutral.
  ///
  /// `vtcrEL2` and `vttbrEL2` are the stage-two input/control and root/VMID
  /// words at the entered kernel's first instruction; `hstrEL2` and
  /// `hacrEL2` are the hypervisor system-register and auxiliary-control trap
  /// words and `cntvoffEL2` the virtual-count offset a guest observes. VTCR_EL2
  /// must be exactly its architectural dormant baseline: bit 31 is the
  /// register's RES1 bit, while every input-size, granule, cacheability,
  /// shareability and level control is zero. The other four words must be
  /// zero. HCR_EL2's exact host baseline is proven
  /// separately and disables stage-two translation, but that master control
  /// does not erase the composition which would become live when the entered
  /// kernel next published a virtual machine. A root, VMID, input-size,
  /// cacheability, system-register trap, auxiliary-trap or virtual-count-offset
  /// residue belongs to
  /// the machine the hypervisor quiesce has ended, not to tarboot's handoff.
  /// The admitted aarch64 profile always has EL2/VHE, so these registers are
  /// architectural rather than optional padding. The trampoline invalidates
  /// the outgoing context's stage-one-and-two guest translations before
  /// clearing the root, mirroring the rv64 `hgatp` boundary; per-guest EL1
  /// register banks remain outside the contract because they were machine
  /// state destroyed by quiesce rather than machine-wide control.
  public static func aarch64HypervisorControlNeutral(
    vtcrEL2: UInt64, vttbrEL2: UInt64, hstrEL2: UInt64, hacrEL2: UInt64,
    cntvoffEL2: UInt64
  ) -> Bool {
    vtcrEL2 == 1 << 31 && vttbrEL2 == 0 && hstrEL2 == 0 && hacrEL2 == 0
      && cntvoffEL2 == 0
  }

  /// aarch64: whether inherited virtual processor identity is exactly the
  /// tarboot-equivalent reset handoff.
  ///
  /// VPIDR_EL2 and VMPIDR_EL2 are hypervisor composition a stopped virtual
  /// machine observed as its processor identity. Their architectural reset
  /// values are the host's physical MIDR_EL1 and MPIDR_EL1, not zero. The
  /// entered kernel therefore requires exact equality of the virtual and
  /// physical pairs: identity written by the replaced hypervisor must not
  /// survive, while the physical identity itself remains machine evidence.
  public static func aarch64ProcessorIdentityControlNeutral(
    vpidrEL2: UInt64, vmpidrEL2: UInt64, midrEL1: UInt64, mpidrEL1: UInt64
  ) -> Bool {
    vpidrEL2 == midrEL1 && vmpidrEL2 == mpidrEL1
  }

  /// aarch64: whether inherited hypervisor stage-two fault-address evidence
  /// is neutral.
  ///
  /// `hpfarEL2` is HPFAR_EL2 at the entered kernel's first instruction. The
  /// encoding is unconditional on the aarch64 EL2 machines this contract
  /// admits, so there is no padding case beyond the represented word itself.
  /// It must be exactly zero. HPFAR is machine-level evidence of the stopped
  /// virtual machine's memory layout, not guest architectural state, and the
  /// entered kernel must not be able to infer it by publishing virtualization.
  public static func aarch64HypervisorFaultAddressNeutral(hpfarEL2: UInt64) -> Bool {
    hpfarEL2 == 0
  }

  /// aarch64: whether inherited hardware dirty-state tracking is neutral.
  ///
  /// `hdbssbrEL2` is the memory base/size composition of FEAT_HDBSS's dirty-
  /// page record ring and `hdbssprodEL2` its producer/status cursor at the
  /// entered kernel's first instruction. Both are zero padding where
  /// ID_AA64MMFR2_EL1.HAFDBS does not encode HDBSS; where present both must
  /// be exactly zero. The exact VTCR_EL2 handoff closes the tracker, but it
  /// does not erase the memory ring or cursor it owned. A surviving base can
  /// continue to name memory whose ownership ended with the replaced kernel,
  /// and a surviving producer index can become visible when the entered
  /// kernel first publishes hardware dirty-state tracking.
  public static func aarch64HardwareDirtyTrackingNeutral(
    hdbssbrEL2: UInt64, hdbssprodEL2: UInt64
  ) -> Bool {
    hdbssbrEL2 == 0 && hdbssprodEL2 == 0
  }

  /// aarch64: whether inherited RAS virtual error state is neutral.
  ///
  /// `vdisrEL2` and `vsesrEL2` are the hypervisor's virtual deferred-error
  /// and virtual SError syndrome registers at the entered kernel's first
  /// instruction, or architectural zero padding where ID_AA64PFR0_EL1.RAS
  /// says the architectural RAS mechanism is absent. Both words must be
  /// exactly zero: they are exception evidence of a machine hypervisor
  /// quiesce ended, not composition the entered kernel may inherit.
  public static func aarch64VirtualErrorControlNeutral(
    vdisrEL2: UInt64, vsesrEL2: UInt64
  ) -> Bool {
    vdisrEL2 == 0 && vsesrEL2 == 0
  }

  /// aarch64: whether inherited nested-virtualization redirection memory
  /// cursor state is neutral.
  ///
  /// `vncrEL2` is VNCR_EL2 at the entered kernel's first instruction, or
  /// architectural zero padding unless ID_AA64MMFR2_EL1.NV enumerates
  /// FEAT_NV2. The word must be exactly zero. Closing HCR_EL2.NV2 makes the
  /// redirection machinery inactive but does not erase the base through
  /// which a later accidental nested-virtualization publication would
  /// redirect system-register accesses into memory the handoff released.
  public static func aarch64NestedVirtualizationControlNeutral(vncrEL2: UInt64) -> Bool {
    vncrEL2 == 0
  }

  /// aarch64: whether inherited extended hypervisor control is neutral.
  ///
  /// `hcrxEL2` is HCRX_EL2 at the entered kernel's first instruction, or
  /// architectural zero padding where ID_AA64MMFR1_EL1.HCX says FEAT_HCX is
  /// absent. The word must be exactly zero. HCRX carries translation-extension,
  /// nested-virtualization, cache-operation, interrupt, memory-system and
  /// optional instruction enables that the master HCR_EL2 baseline does not
  /// erase; zero is the fail-closed boundary until the entered kernel
  /// republishes the machine surfaces it admits.
  public static func aarch64ExtendedHypervisorControlNeutral(hcrxEL2: UInt64) -> Bool {
    hcrxEL2 == 0
  }

  /// aarch64: whether inherited fine-grained hypervisor trap policy is
  /// neutral.
  ///
  /// The first six parameters are the first-generation system-register,
  /// instruction, debug and activity-monitor trap controls; the final five
  /// are the second-generation register file. Every sample is exactly zero
  /// at the entered kernel's first instruction. Registers whose feature is
  /// absent contribute architectural zero padding: the first-generation file
  /// exists only when ID_AA64MMFR0_EL1.FGT is nonzero, HAFGRTR_EL2 only when
  /// FEAT_AMUv1 also exists, and the second-generation file only when the
  /// FGT field enumerates FEAT_FGT2. Zero is the fail-closed boundary of
  /// the file and erases the replaced kernel's trap-selection policy.
  /// Positive-polarity trap enables are inactive, negative-polarity
  /// permissions are not granted, and no old selection can affect the first
  /// user or virtual-machine composition the entered kernel publishes.
  public static func aarch64FineGrainedTrapControlNeutral(
    hfgrtrEL2: UInt64, hfgwtrEL2: UInt64, hfgitrEL2: UInt64,
    hdfgrtrEL2: UInt64, hdfgwtrEL2: UInt64, hafgrtrEL2: UInt64,
    hfgrtr2EL2: UInt64, hfgwtr2EL2: UInt64, hfgitr2EL2: UInt64,
    hdfgrtr2EL2: UInt64, hdfgwtr2EL2: UInt64
  ) -> Bool {
    hfgrtrEL2 == 0 && hfgwtrEL2 == 0 && hfgitrEL2 == 0
      && hdfgrtrEL2 == 0 && hdfgwtrEL2 == 0 && hafgrtrEL2 == 0
      && hfgrtr2EL2 == 0 && hfgwtr2EL2 == 0 && hfgitr2EL2 == 0
      && hdfgrtr2EL2 == 0 && hdfgwtr2EL2 == 0
  }

  /// aarch64: whether inherited GIC virtual CPU-interface state is neutral.
  ///
  /// `ichHCREL2` and `ichVMCREL2` are the hypervisor-control and virtual
  /// machine-control words at the entered kernel's first instruction.
  /// ICH_HCR_EL2's writeable maintenance, trap and enable controls occupy
  /// bits 14...10 and 7...0 and must all be clear; architecturally reserved
  /// lanes are malformed machine evidence rather than opaque residue. Its
  /// EOIcount bits are machine-maintained completion state rather than
  /// writeable hypervisor control composition, so they alone are outside this
  /// exact proof. ICH_VMCR_EL2 carries no machine-owned
  /// status and must be exactly
  /// zero: its group enables, acknowledgement control, priority mask and
  /// binary-point composition are the stopped virtual machine's interrupt
  /// policy, not handoff state.
  ///
  /// `listRegisterOr` and `activePriorityOr` are the entered kernel's
  /// OR-reductions of every implemented ICH_LRn_EL2 register and every
  /// implemented ICH_AP0Rn_EL2/ICH_AP1Rn_EL2 active-priority word. Both must
  /// be zero: a surviving list entry is an unclaimed virtual interrupt, and a
  /// surviving active-priority bit is execution-preemption state of the
  /// machine the hypervisor quiesce ended. `listRegisterCount` must be the
  /// architectural count one through sixteen decoded from ICH_VTR_EL2, and
  /// `preemptionBitCount` the architectural width five through seven from the
  /// same register. The widths are machine evidence rather than residue;
  /// refusing an impossible width prevents a partial fixed-width sample from
  /// being mistaken for neutrality. The admitted aarch64 machine profile has
  /// EL2 and the GIC system-register interface, so these registers are
  /// architectural rather than optional padding.
  public static func aarch64InterruptVirtualizationNeutral(
    ichHCREL2: UInt64, ichVMCREL2: UInt64,
    listRegisterOr: UInt64, activePriorityOr: UInt64,
    listRegisterCount: UInt64, preemptionBitCount: UInt64
  ) -> Bool {
    let machineEOICountMask: UInt64 = 0xf800_0000
    return ichHCREL2 & ~machineEOICountMask == 0 && ichVMCREL2 == 0
      && listRegisterOr == 0 && activePriorityOr == 0
      && (1...16).contains(listRegisterCount) && (5...7).contains(preemptionBitCount)
  }

  /// aarch64: whether inherited GIC physical CPU-interface control state is
  /// neutral.
  ///
  /// The six control words are the physical interface's writeable
  /// composition at the entered kernel's first instruction. `iccIGRPEN0EL1`
  /// and `iccIGRPEN1EL1` are the group-zero and group-one delivery enables,
  /// `iccPMREL1` the priority mask, `iccBPR0EL1` and `iccBPR1EL1` the binary
  /// points and `iccCTLREL1` the control word; all six must be exactly zero
  /// except that ICC_CTLR_EL1's read-only capability lanes are machine
  /// evidence rather than residue. Zero is fail closed rather than one
  /// possible policy: no group signalled, no priority passed and no group
  /// split is the state the entered kernel replaces with its own proven
  /// composition, exactly as after a tarboot boot. A nonzero enable or mask
  /// would instead decide which pending interrupt becomes deliverable when
  /// the entered kernel first unmasks, before its own section 18 interrupt
  /// composition has run; a nonzero binary point or end-of-interrupt mode is
  /// the replaced kernel's preemption and completion policy surviving into
  /// that composition.
  ///
  /// `activePriorityOr` is the entered kernel's OR-reduction of every
  /// implemented ICC_AP0Rn_EL1/ICC_AP1Rn_EL1 active-priority word of both
  /// groups and must be zero: a surviving bit suppresses preemption in a
  /// machine the handoff has already released, which is why Tarwin's own
  /// CPU-interface initialization erases the same banks after a firmware or
  /// warm-reset handoff. ICC_CTLR_EL1's PRIbits lane carries the implemented
  /// priority width as machine evidence and must decode inside the
  /// architectural four-to-eight-bit lane; an impossible width means the
  /// fixed-width sample cannot see every implemented bank, so the sample is
  /// not evidence of neutrality. In-service running-priority state is
  /// machine-maintained completion evidence of interrupts that already
  /// fired, exactly like ICH_HCR_EL2's EOIcount, and is deliberately outside
  /// this writeable-file contract. The admitted aarch64 machine profile has
  /// the GIC system-register interface, so these registers are architectural
  /// rather than optional padding.
  public static func aarch64InterruptControlNeutral(
    iccIGRPEN0EL1: UInt64, iccIGRPEN1EL1: UInt64, iccPMREL1: UInt64,
    iccBPR0EL1: UInt64, iccBPR1EL1: UInt64, iccCTLREL1: UInt64,
    activePriorityOr: UInt64
  ) -> Bool {
    // PRIbits (bits 10...8), IDbits (bits 13...11), SEIS (bit 14) and A3V
    // (bit 15) are read-only machine capabilities, not writeable residue.
    let machineCapabilityMask: UInt64 = 0xff00
    let priorityBitCount = ((iccCTLREL1 >> 8) & 0x7) + 1
    return iccIGRPEN0EL1 == 0 && iccIGRPEN1EL1 == 0 && iccPMREL1 == 0
      && iccBPR0EL1 == 0 && iccBPR1EL1 == 0
      && iccCTLREL1 & ~machineCapabilityMask == 0
      && activePriorityOr == 0 && (4...8).contains(priorityBitCount)
  }

  /// aarch64: whether active performance-monitor counting, overflow and
  /// user-access state is neutral.
  ///
  /// `pmuEvidence` is nonzero when machine evidence names an architected
  /// PMUv3 train. With no PMU all samples are architectural zero padding.
  /// Otherwise the PMCR global enable must be clear, every implemented event
  /// and cycle counter enable clear, every overflow-interrupt enable clear,
  /// sticky overflow state clear and lower-EL register access closed. PMCR
  /// bits other than the master enable are composition policy inert while
  /// counting is closed, and the read-only implemented-counter field is not
  /// part of this exact shape. Event values and event-type filters are also
  /// inert once their enables are closed. Sticky overflow state is different:
  /// it is a pending interrupt cause which would become live again when the
  /// entered kernel enabled its own watchdog or profiling composition.
  public static func aarch64PerformanceMonitorNeutral(
    pmcrEL0: UInt64, counterEnable: UInt64, interruptEnable: UInt64,
    overflowStatus: UInt64, userEnable: UInt64, pmuEvidence: UInt64
  ) -> Bool {
    guard pmuEvidence != 0 else {
      return pmcrEL0 == 0 && counterEnable == 0 && interruptEnable == 0
        && overflowStatus == 0 && userEnable == 0
    }
    return pmcrEL0 & 1 == 0 && counterEnable == 0 && interruptEnable == 0
      && overflowStatus == 0 && userEnable == 0
  }

  /// aarch64: whether inherited activity-monitor user access is neutral.
  ///
  /// `amuserenrEL0` is AMUSERENR_EL0 at the entered kernel's first
  /// instruction where ID_AA64PFR0_EL1.AMU enumerates FEAT_AMUv1 or
  /// FEAT_AMUv1p1, and zero padding where the feature is absent or carries a
  /// reserved encoding. It must be exactly zero. Counter operation itself is
  /// platform-owned frequency evidence and is deliberately outside this
  /// control word: the trampoline must not stop or reprogram the counters
  /// whose delivery the power and scheduler compositions measure. The user
  /// grant to read those counters is nevertheless access policy of the
  /// kernel being replaced, exactly like PMUSERENR_EL0. Zero closes every
  /// architected and auxiliary group grant until the entered kernel
  /// deliberately publishes one.
  public static func aarch64ActivityMonitorAccessNeutral(amuserenrEL0: UInt64) -> Bool {
    amuserenrEL0 == 0
  }

  /// aarch64: whether inherited memory-partitioning control is neutral.
  ///
  /// MPAM presence is the union of the legacy major/minor train in
  /// ID_AA64PFR0_EL1/ID_AA64PFR1_EL1 and the MPAM 2 extension field in
  /// ID_AA64PFR2_EL1. `el3Evidence` determines whether MPAMEN is writable
  /// kernel residue or a read-only reflection of EL3-owned machine state.
  /// MPAM0_EL1 is the stopped lower-exception selection, MPAM2_EL2 the live
  /// host selection and MPAM1_EL12 the dormant non-host half reached through
  /// its EL12 alias. MPAMSM_EL1 is the streaming-SME selection. In the
  /// legacy train MPAM2/MPAM1 also carry MPAMEN and trap/composition bits;
  /// in MPAM 2 those controls move to MPAMCTL_EL2 and MPAMCTL_EL12 and the
  /// selection words themselves are exact-zero identifier state.
  ///
  /// Legacy hypervisor virtualization uses MPAMHCR_EL2, MPAMVPMV_EL2 and an
  /// implementation-sized MPAMVPMn_EL2 bank counted by VPMR_MAX plus one.
  /// MPAM 2 instead uses memory-resident virtual-identifier structures named
  /// by MPAMVIDCR_EL2 and reports their faults in MPAMVIDSR_EL2. All kernel-
  /// owned control, pointer, status and implemented mapping words must be
  /// exactly zero, except that MPAMEN may read as the EL3-owned machine-wide
  /// enable. Absent trains and absent optional surfaces contribute zero
  /// padding.
  public static func aarch64MemoryPartitioningNeutral(
    mpamEvidence: UInt64, el3Evidence: UInt64, mpamv2Evidence: UInt64,
    mpamidrEL1: UInt64,
    mpam0EL1: UInt64, mpam2EL2: UInt64, mpam1EL12: UInt64, mpamsmEL1: UInt64,
    mpamhcrEL2: UInt64, mpamvpmvEL2: UInt64, vpmCount: Int,
    mpamctl2EL2: UInt64, mpamctl1EL12: UInt64,
    mpamvidcrEL2: UInt64, mpamvidsrEL2: UInt64,
    virtualPartitionMaps: borrowing InlineArray<8, UInt64>
  ) -> Bool {
    guard mpamEvidence != 0 else {
      guard mpamv2Evidence == 0 && mpamidrEL1 == 0 && mpam0EL1 == 0 && mpam2EL2 == 0
        && mpam1EL12 == 0 && mpamsmEL1 == 0 && mpamhcrEL2 == 0 && mpamvpmvEL2 == 0
        && vpmCount == 0 && mpamctl2EL2 == 0 && mpamctl1EL12 == 0
        && mpamvidcrEL2 == 0 && mpamvidsrEL2 == 0
      else { return false }
      for index in 0..<8 {
        if virtualPartitionMaps[index] != 0 { return false }
      }
      return true
    }

    let writableControlMask = ~(UInt64(1) << 63)
    func controlNeutral(_ value: UInt64) -> Bool {
      el3Evidence != 0 ? value & writableControlMask == 0 : value == 0
    }

    if mpamv2Evidence != 0 {
      guard mpam0EL1 == 0 && mpam2EL2 == 0 && mpam1EL12 == 0 && mpamsmEL1 == 0
      else { return false }
      guard controlNeutral(mpamctl2EL2) && controlNeutral(mpamctl1EL12)
      else { return false }
      guard mpamhcrEL2 == 0 && mpamvidcrEL2 == 0 && mpamvidsrEL2 == 0
      else { return false }
      guard mpamvpmvEL2 == 0 && vpmCount == 0 else { return false }
      for index in 0..<8 {
        if virtualPartitionMaps[index] != 0 { return false }
      }
      return true
    }

    guard mpamctl2EL2 == 0 && mpamctl1EL12 == 0 && mpamvidcrEL2 == 0
      && mpamvidsrEL2 == 0
    else { return false }
    guard mpam0EL1 == 0 && controlNeutral(mpam2EL2) && controlNeutral(mpam1EL12)
      && mpamsmEL1 == 0
    else { return false }
    guard mpamhcrEL2 == 0 && mpamvpmvEL2 == 0 else { return false }
    guard mpamidrEL1 & (UInt64(1) << 17) != 0 else { return vpmCount == 0 }
    let implementedCount = Int((mpamidrEL1 >> 18) & 7) + 1
    guard vpmCount == implementedCount else { return false }
    for index in 0..<implementedCount {
      if virtualPartitionMaps[index] != 0 { return false }
    }
    return true
  }

  /// aarch64: whether inherited MPAM PE-side bandwidth control is neutral.
  ///
  /// HARDLIM is RAO/WI machine behavior when MPAMBWIDR_EL1.MAX_LIM reports a
  /// hard-limit-only implementation, so only that fixed bit is masked.  Every
  /// writable enable, scaling, trap, limit-fraction and cap bit must be zero.
  public static func aarch64MemoryBandwidthNeutral(
    bandwidthEvidence: UInt64, mpamidrEL1: UInt64, mpambwidrEL1: UInt64,
    mpambw0EL1: UInt64, mpambw2EL2: UInt64, mpambw1EL12: UInt64,
    mpambwsmEL1: UInt64, mpambwcapEL2: UInt64
  ) -> Bool {
    guard bandwidthEvidence != 0 else {
      return mpambwidrEL1 == 0 && mpambw0EL1 == 0 && mpambw2EL2 == 0
        && mpambw1EL12 == 0 && mpambwsmEL1 == 0 && mpambwcapEL2 == 0
    }
    var mask = ~UInt64(0)
    if (mpambwidrEL1 >> 30) & 3 == 2 {
      mask &= ~(UInt64(1) << 61)
    }
    guard mpambw0EL1 & mask == 0 && mpambw2EL2 & mask == 0
      && mpambw1EL12 & mask == 0 && mpambwsmEL1 & mask == 0
    else { return false }
    guard mpambwcapEL2 == 0 else { return false }
    return mpamidrEL1 & (UInt64(1) << 56) != 0
  }

  /// aarch64: whether inherited banked exception state is neutral.
  ///
  /// The four live host samples are SPSR_EL2, ELR_EL2, ESR_EL2 and FAR_EL2;
  /// the four dormant non-host samples are the same architectural bank
  /// reached through their EL12 aliases at the entered kernel's first
  /// instruction. All eight must be exactly zero. None is live execution
  /// state because the trampoline enters the replacement kernel by a branch,
  /// not by taking or returning from an exception. A surviving link,
  /// saved-status, syndrome or fault-address word is therefore evidence of
  /// the machine being replaced: it can disclose where that machine stopped
  /// or faulted and can be consumed again by the first exception composition
  /// that uses the bank. The dormant half is not initial machine state merely
  /// because no lower machine is running; in Tarwin's VHE host regime the
  /// plain EL1 encodings redirect to host state, so the trampoline and the
  /// evidence path use the architectural EL12 aliases. Zero is the exact
  /// no-inherited-exception boundary rather than a fabricated meaningful
  /// exception frame.
  public static func aarch64ExceptionStateNeutral(
    spsrEL2: UInt64, elrEL2: UInt64, esrEL2: UInt64, farEL2: UInt64,
    spsrEL12: UInt64, elrEL12: UInt64, esrEL12: UInt64, farEL12: UInt64
  ) -> Bool {
    spsrEL2 == 0 && elrEL2 == 0 && esrEL2 == 0 && farEL2 == 0
      && spsrEL12 == 0 && elrEL12 == 0 && esrEL12 == 0 && farEL12 == 0
  }

  /// aarch64: whether inherited auxiliary fault status is neutral.
  ///
  /// The two live host samples are AFSR0_EL2 and AFSR1_EL2; the two dormant
  /// non-host samples are the same architectural file reached through its
  /// EL12 aliases at the entered kernel's first instruction. All four must be
  /// exactly zero. The contents are implementation-defined auxiliary syndrome
  /// rather than control, but they are still machine evidence associated with
  /// the exception bank: implementations can record additional fault meaning
  /// there, and a surviving word can disclose or be misattributed as the
  /// replaced machine's fault composition. The dormant half is not initial
  /// machine state merely because no lower machine is running. Zero is the
  /// exact no-inherited-auxiliary-syndrome boundary; the entered kernel does
  /// not need a fabricated meaningful auxiliary value before it publishes its
  /// own exception composition.
  public static func aarch64AuxiliaryFaultStatusNeutral(
    afsr0EL2: UInt64, afsr1EL2: UInt64, afsr0EL12: UInt64, afsr1EL12: UInt64
  ) -> Bool {
    afsr0EL2 == 0 && afsr1EL2 == 0 && afsr0EL12 == 0 && afsr1EL12 == 0
  }

  /// aarch64: whether inherited RAS deferred-error syndrome is neutral.
  ///
  /// `disrEL1` is DISR_EL1 sampled at the entered kernel's first instruction
  /// where ID_AA64PFR0_EL1.RAS enumerates an architectural RAS train, and
  /// zero padding where the feature is absent. It must be exactly zero. The
  /// register is the physical deferred-error syndrome file, not the virtual
  /// error-injection pair erased with hypervisor composition: VDISR_EL2 is
  /// what a hypervisor presents to a lower machine, while DISR_EL1 is the
  /// host machine's own deferred error evidence. A nonzero word at this
  /// boundary is an error consumed or recorded by the machine being replaced,
  /// not initial state of the entered kernel. Zero is the exact no-pending
  /// inherited deferred-error boundary.
  public static func aarch64DeferredErrorStatusNeutral(disrEL1: UInt64) -> Bool {
    disrEL1 == 0
  }

  /// aarch64: whether inherited exception-vector control is neutral.
  ///
  /// `vbarEL2` is the live host vector base and `vbarEL12` the dormant
  /// non-host vector base at the first instruction of the entered kernel.
  /// Both must be zero: a nonzero live vector is control over every later
  /// synchronous exception chosen by the kernel being replaced, whose memory
  /// the soft-reboot handoff has already made reusable, while the dormant
  /// word is the same exception-control composition waiting to become live
  /// with a later lower-machine publication. In Tarwin's VHE host regime the
  /// dormant register is written through its VBAR_EL12 alias because the
  /// plain EL1 encoding redirects to host state. Zero is not a vector the
  /// entered kernel uses; it is the fail-closed boundary before that kernel
  /// publishes its own exception composition. An unexpected exception in
  /// that interval cannot resume meaningful execution either way, and must
  /// not enter code owned by the old kernel.
  public static func aarch64TrapVectorNeutral(vbarEL2: UInt64, vbarEL12: UInt64) -> Bool {
    vbarEL2 == 0 && vbarEL12 == 0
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
  /// switch. PCE (bit 8) is the old kernel's grant of user performance-counter
  /// reads, KL (bit 19) its Key Locker instruction activation, and UINTR
  /// (bit 25) its user-interrupt delivery mechanism; none is part of the
  /// tarboot handoff. LASS (bit 27) is the kernel's linear-address-space separation policy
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
  /// RFLAGS.DF (bit 10) is direction control rather than arithmetic residue:
  /// while set it reverses the memory extent of every string instruction.
  /// RFLAGS.IF (bit 9) is the processor's interrupt-acceptance mask, while
  /// IOPL (bits 12 and 13) and NT (bit 14) are legacy privilege/task
  /// composition. They are machine-control state rather than the transient
  /// arithmetic flags, so none may be inherited from the machine being
  /// replaced. TF is pre-handoff debug quiesce state because a set trap flag
  /// would trap the helper's first instruction before any neutralization;
  /// RF is architecturally transient.
  /// CR0.CD (bit 30) and NW (bit 29) are the replaced kernel's cache-disable
  /// and not-write-through memory-control state. They are not mode bits of
  /// long mode: either one changes what the entered kernel's first memory
  /// accesses mean before its memory-type composition has run, so both must
  /// be clear exactly as they are in tarboot's handoff. CR0.EM (bit 2) and
  /// CR0.TS (bit 3) are the replaced kernel's x87/vector
  /// availability and lazy-save controls: tarboot enters the kernel with
  /// architectural x87/SSE usable and no inherited task-switch fault, so
  /// both must be clear. CR4.OSFXSR (bit 9) and OSXMMEXCPT (bit 10) are the
  /// architectural SSE handoff baseline and must be set. CR4.OSXSAVE (bit 18)
  /// is not: section 6.7's composition enables XSAVE after entry, so an
  /// inherited open OSXSAVE would be the replaced kernel's component-control
  /// composition rather than tarboot-equivalent state.
  /// These are the replaced kernel's access or execution-control policy even
  /// though they are not all CR4 controls. CR4.SMXE (bit 14) and CR4.VMXE
  /// (bit 13), and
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
  /// switch. The pre-jump helper normalizes RFLAGS' control bits before the
  /// copied page becomes live, the trampoline closes AC before clearing SMAP,
  /// clears CET with the other CR4 controls, clears WP before writing CR3 and
  /// clears DF before the final branch; other
  /// architectural CR4, CR0 and EFER bits, such as PAE, PE, PG, LME, LMA and
  /// NXE, are part of long mode rather than old-kernel state.
  public static func x64Neutral(
    cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64, rflags: UInt64
  ) -> Bool {
    let physicalRootMask = UInt64(0x000f_ffff_ffff_f000)
    return cr0 & ((1 << 30) | (1 << 29) | (1 << 16) | (1 << 3) | (1 << 2)) == 0
      && cr3 & ~physicalRootMask == 0
      && efer & (1 << 12) == 0
      && rflags & ((1 << 18) | (1 << 14) | (3 << 12) | (1 << 10) | (1 << 9)) == 0
      && efer & 1 == 0 && cr4 & (1 << 2) != 0
      && cr4 & ((1 << 9) | (1 << 10)) == ((1 << 9) | (1 << 10))
      && cr4 & ((UInt64(1) << 32) | (1 << 28) | (1 << 27) | (1 << 25) | (1 << 24) | (1 << 23)
        | (1 << 22) | (1 << 21) | (1 << 20) | (1 << 19) | (1 << 18) | (1 << 17) | (1 << 16)
        | (1 << 14) | (1 << 13) | (1 << 12) | (1 << 11) | (1 << 8) | (1 << 7)) == 0
  }

  /// x64: whether inherited AMD SVM host-state ownership is neutral.
  ///
  /// `vmHsavePA` is the `VM_HSAVE_PA` sample at the entered kernel's first
  /// instruction where CPUID enumerates the SVM instruction family, and zero
  /// padding where the feature is absent. It must be exactly zero. Clearing
  /// EFER.SVME makes VMRUN unavailable, but does not erase the host-state page
  /// pointer: a surviving nonzero address is still the replaced kernel's
  /// ownership of the save area every later VMRUN would use. The entered
  /// kernel's cold-start activation treats nonzero `VM_HSAVE_PA` as
  /// pre-existing ownership evidence and refuses to overwrite it, so carrying
  /// the pointer across the jump would make the next kernel unable to publish
  /// SVM safely even though the enable bit itself is closed. Zero is the
  /// unowned architectural handoff; the entered kernel pins and publishes its
  /// own host-state page before enabling SVM. Intel VMX has no equivalent
  /// persistent host-state MSR: VMX operation teardown and VMCS ownership are
  /// hypervisor-quiesce state rather than a copied-trampoline register file.
  public static func x64VirtualizationHostStateNeutral(vmHsavePA: UInt64) -> Bool {
    vmHsavePA == 0
  }

  /// x64: whether inherited XSAVE component control is exactly tarboot's
  /// baseline.
  ///
  /// `xcr0` is the XCR0 sample at the entered kernel's first instruction.
  /// The architectural reset and tarboot handoff state has only the x87
  /// component enabled. SSE and AVX are mandatory in the admitted x64
  /// profile, but section 6.7's own composition is what enables them through
  /// OSXSAVE/XCR0 after entry; they must not already be the replaced
  /// kernel's composition. AVX-512, protection-key, MPX, CET user state,
  /// AMX and any later architectural component are likewise per-system
  /// composition owned by the entered kernel. XCR0 exists because the
  /// admitted profile includes XSAVE/AVX; processors without that
  /// architectural floor never reach the soft-reboot trampoline.
  public static func x64ExtendedStateControlNeutral(xcr0: UInt64) -> Bool {
    xcr0 == 1
  }

  /// x64: whether inherited XSAVE supervisor-component control is neutral.
  ///
  /// `xss` is the `IA32_XSS` sample at the entered kernel's first
  /// instruction where XSAVES is implemented, and zero where the register
  /// does not exist. It must be exactly zero. XCR0's reset does not make
  /// this word inert: it independently selects supervisor components such as
  /// CET supervisor state in every later XSAVE frame layout. Leaving a
  /// nonzero mask across the jump would let the replaced kernel choose the
  /// shape of state the entered kernel has not yet composed. The trampoline
  /// writes zero before closing OSXSAVE; the entered kernel republishes any
  /// supervisor components only with its own vector/control-flow composition.
  public static func x64SupervisorExtendedStateControlNeutral(xss: UInt64) -> Bool {
    xss == 0
  }

  /// x64: whether inherited lazy extended-component fault control is neutral.
  ///
  /// `xfd` is the `IA32_XFD` sample at the entered kernel's first instruction
  /// where the XFD mechanism is implemented, and zero where it is not. It
  /// must be exactly zero. The stopped thread's lazy AMX or future-component
  /// policy is not tarboot's initial machine state, and an armed fault can
  /// change the behaviour of the entered kernel's first use of an optional
  /// component before its per-thread vector composition exists. Zero is the
  /// architectural reset handoff; the entered kernel arms bit 18 itself for
  /// each ordinary incoming user thread that uses lazy AMX admission.
  public static func x64ExtendedStateFaultControlNeutral(xfd: UInt64) -> Bool {
    xfd == 0
  }

  /// x64: whether inherited extended-component fault evidence is neutral.
  ///
  /// `xfdError` is the `IA32_XFD_ERR` sample at the entered kernel's first
  /// instruction where the XFD mechanism is implemented, and zero where it
  /// is not. It must be exactly zero. The register is sticky machine
  /// evidence naming the component whose first use faulted for the stopped
  /// thread; it is independent of the lazy-fault control mask and is not
  /// erased by resetting that mask. A surviving component number would make
  /// the entered kernel's first device-not-available dispatch attribute a
  /// fault of the machine being replaced to its own lazy-vector operation.
  /// Zero is tarboot's reset handoff. The entered kernel preserves and
  /// clears the register itself when classifying a real first-use fault of
  /// a thread it owns.
  public static func x64ExtendedStateFaultEvidenceNeutral(xfdError: UInt64) -> Bool {
    xfdError == 0
  }

  /// x64: whether inherited ordinary and wide vector-register state is
  /// neutral.
  ///
  /// The x87 samples are the legacy environment at the entered kernel's
  /// first instruction: control word, status word and full tag word. FNINIT's
  /// architectural reset is exactly control `0x37f`, status zero and every
  /// data-register tag empty (`0xffff`). `x87ExceptionOr` is the scalar OR
  /// reduction of environment bytes 12...27, covering the exception
  /// instruction/data pointers, selectors and last opcode erased by FNINIT.
  /// `mxcsr` is the exact SSE control/status reset word `0x1f80`. `x87DataOr` is the
  /// scalar OR reduction of the eight physical 80-bit x87/MMX storage
  /// registers as exposed through the fixed XSAVE legacy region: FNINIT tags
  /// the file empty but does not erase those registers. The remaining
  /// parameters are scalar OR reductions over the architectural xmm, ymm,
  /// zmm and opmask lane files in that order, zero-padded where a wider lane
  /// does not exist. Resetting XCR0 does not initialize any of these lanes:
  /// even after AVX or AVX-512 components are closed, the stopped thread's
  /// bits remain physical machine state and become observable again if the
  /// entered kernel later opens the same component. Exact zero reduction is
  /// therefore the handoff boundary for every lane byte, while the x87 and
  /// SSE control words are exact reset values rather than generic zero.
  public static func x64VectorStateNeutral(
    x87Control: UInt64, x87Status: UInt64, x87Tag: UInt64, mxcsr: UInt64,
    x87ExceptionOr: UInt64, x87DataOr: UInt64, xmmOr: UInt64, ymmOr: UInt64,
    zmmOr: UInt64, opmaskOr: UInt64
  ) -> Bool {
    x87Control == 0x37f && x87Status == 0 && x87Tag == 0xffff && mxcsr == 0x1f80
      && x87ExceptionOr == 0 && x87DataOr == 0 && xmmOr == 0 && ymmOr == 0 && zmmOr == 0
      && opmaskOr == 0
  }

  /// x64: whether inherited user protection-key state is neutral.
  ///
  /// `pkru` is the user protection-key register at the entered kernel's
  /// first instruction where user protection keys exist, and zero where they
  /// do not. Unlike the supervisor `IA32_PKRS` word, PKRU is per-thread user
  /// machine state. Clearing CR4.PKE makes it inaccessible but does not
  /// erase it; a nonzero access-disable/write-disable pair would become live
  /// again when the entered kernel enabled user keys for its own pages. Zero
  /// is the reset and fail-closed handoff because no user page-key policy of
  /// the replaced machine survives.
  public static func x64UserProtectionKeyStateNeutral(pkru: UInt64) -> Bool {
    pkru == 0
  }

  /// x64: whether inherited AMX tile composition is neutral.
  ///
  /// `tileConfigurationOr` is a scalar OR reduction over the architectural
  /// 64-byte tile configuration, zero-padded where AMX tile state does not
  /// exist. TILERELEASE both zeroes tile data and returns the configuration
  /// to its zero init state. A surviving nonzero palette, start row, row
  /// count or column-byte count is not inert bookkeeping: it decides how the
  /// first later tile-data load or arithmetic instruction interprets the
  /// architectural tile file, so no part of it may cross the soft-reboot
  /// boundary.
  public static func x64AMXTileControlNeutral(tileConfigurationOr: UInt64) -> Bool {
    tileConfigurationOr == 0
  }

  /// x64: whether inherited supervisor protection-key control is neutral.
  ///
  /// `pkrs` is the `IA32_PKRS` sample at the entered kernel's first
  /// instruction where supervisor protection keys are implemented, and zero
  /// where they are not. It must be exactly zero. Clearing CR4.PKS makes the
  /// register inactive; it does not erase the replaced kernel's dormant
  /// access policy. A nonzero pair would become live again when the entered
  /// kernel enabled PKS, changing the meaning of supervisor pages before that
  /// kernel had classified them with its own protected-data composition.
  /// Zero is both the architectural reset state and fail-closed access
  /// policy; the entered kernel republishes nonzero restrictions only after
  /// installing and proving its key ownership.
  public static func x64ProtectionKeyControlNeutral(pkrs: UInt64) -> Bool {
    pkrs == 0
  }

  /// x64: whether inherited page-attribute-table control is exactly the
  /// architectural handoff.
  ///
  /// `pat` is the `IA32_PAT` sample at the entered kernel's first instruction
  /// where CPUID leaf 1 reports the mechanism, and zero where it does not.
  /// `patEvidence` is nonzero exactly when machine-wide execution evidence
  /// reports PAT. PAT is control rather than register contents: its eight
  /// entries decide which cache attribute every page-table memory-type index
  /// means. A replaced kernel's entries would therefore reinterpret the
  /// entered kernel's first page walks and memory accesses before that
  /// kernel's memory-type composition had run. The exact architectural reset
  /// table is WB, WT, UC-minus, UC in both halves, or `0x0007040600070406`;
  /// exact equality matters because changing even a rarely used entry is
  /// dormant memory-type policy which becomes live when a later page uses its
  /// index. PAT's ordinary entries are the operating system's composition,
  /// unlike MTRR state whose correct handoff is platform firmware policy.
  public static func x64MemoryTypeControlNeutral(pat: UInt64, patEvidence: UInt64) -> Bool {
    guard patEvidence != 0 else { return pat == 0 }
    return pat == 0x0007_0406_0007_0406
  }

  /// x64: whether inherited hardware-feedback memory ownership is neutral.
  ///
  /// `pointer` is the `IA32_HW_FEEDBACK_PTR` sample and `configuration` the
  /// `IA32_HW_FEEDBACK_CONFIG` sample at the entered kernel's first
  /// instruction where the machine enumerates the Hardware Feedback
  /// Interface, and zero padding where it does not. Both must be exactly
  /// zero. The pointer's valid bit publishes the physical page hardware may
  /// update asynchronously; the configuration's enable bit controls that
  /// writer. Neither is reset by stopping user execution or masking ordinary
  /// interrupts. A surviving pair would let hardware keep writing feedback
  /// into memory whose ownership the handoff has transferred, or make a
  /// partial later composition reinterpret the replaced kernel's table.
  /// Zero is the architectural unowned handoff: the entered kernel allocates,
  /// publishes and enables its own feedback table only after its power and
  /// scheduler composition has run. On a multi-package machine this evidence
  /// is exact for the package executing the trampoline; HFI instances of
  /// other packages are machine/power quiesce state because the memory-free
  /// copied page cannot execute MSR writes there.
  public static func x64HardwareFeedbackControlNeutral(pointer: UInt64, configuration: UInt64)
    -> Bool
  {
    pointer == 0 && configuration == 0
  }

  /// x64: whether inherited logical-processor Thread Director control is
  /// neutral.
  ///
  /// `control` is the `IA32_HW_FEEDBACK_THREAD_CONFIG` sample at the entered
  /// kernel's first instruction where CPUID leaf six enumerates Intel Thread
  /// Director, and zero padding where it does not. The low enable bit turns
  /// on logical-processor execution-class tracking and makes the resulting
  /// class feedback available to scheduling composition. That is scheduler
  /// ownership rather than passive capability information: clearing the
  /// control also clears the history accumulated for the logical processor.
  /// A surviving nonzero control would let the replaced kernel's feedback
  /// composition and its accumulated execution history continue across the
  /// handoff. Zero is the architectural disabled reset handoff. The
  /// read-only class-feedback MSR is evidence derived from that history, not
  /// independently writable control, and the package feedback table is the
  /// separate `x64HardwareFeedbackControlNeutral` surface. The other logical
  /// processors are already wait-for-SIPI at the jump, whose architectural
  /// processing resets their local enables.
  public static func x64ThreadDirectorControlNeutral(control: UInt64) -> Bool {
    control == 0
  }

  /// x64: whether inherited user-interrupt control state is neutral.
  ///
  /// The samples are the six `IA32_UINTR` registers at the entered kernel's
  /// first instruction where CPUID enumerates user interrupts, and zero
  /// padding where it does not. `request` is the pending user-interrupt
  /// request bitmap, `handler` and `stackAdjust` the receiving thread's
  /// entry composition, `misc` the notification-vector and target-table-size
  /// composition, `postedInterrupt` the linear address of the posted-interrupt
  /// descriptor hardware uses for notification ownership, and `targetTable`
  /// the sender-side routing-table composition. `flag` is the exact zero-or-one
  /// TESTUI answer for UIF. All seven samples must be exactly zero. UIF is
  /// architectural thread state distinct from `IA32_UINTR_MISC`: bit 63 of
  /// that MSR is reserved even though the XSAVE image carries UIF as bit 63
  /// of the same 8-byte component word, so a zero MSR write cannot clear it.
  /// Clearing CR4.UINTR stops delivery but does not erase this per-thread
  /// state: pending requests, handler memory identity, descriptor ownership,
  /// sender routing and the delivery mask become live again when the entered
  /// kernel enables the mechanism. Zero is the architectural initial
  /// configuration of every user-interrupt register including UIF, and
  /// therefore the unowned handoff.
  /// The separate `IA32_XSS` component mask is proved with supervisor XSAVE
  /// control rather than substituted for this register file.
  public static func x64UserInterruptControlNeutral(
    request: UInt64, handler: UInt64, stackAdjust: UInt64, misc: UInt64,
    postedInterrupt: UInt64, targetTable: UInt64, flag: UInt64
  ) -> Bool {
    request == 0 && handler == 0 && stackAdjust == 0 && misc == 0
      && postedInterrupt == 0 && targetTable == 0 && flag == 0
  }

  /// x64: whether inherited APX extended general-purpose register state is
  /// neutral.
  ///
  /// `extendedRegisterOr` is the scalar OR reduction of architectural
  /// registers R16 through R31 at the entered kernel's first instruction,
  /// zero-padded where the complete APX instruction and XSAVE-component
  /// machine contract does not exist. The ordinary integer-register proof
  /// ends at R15; APX's extended lanes are additional live thread state.
  /// Closing their XSAVE component decides only what later context operations
  /// preserve and does not initialize the physical registers. Zero is the
  /// architectural initial state of a newly initialized component and the
  /// unowned handoff.
  public static func x64APXRegisterStateNeutral(extendedRegisterOr: UInt64) -> Bool {
    extendedRegisterOr == 0
  }

  /// x64: whether inherited user-wait and user-monitor control is neutral.
  ///
  /// `umwaitControl` is the `IA32_UMWAIT_CONTROL` sample where WAITPKG
  /// exists, and zero padding where it does not. `ignoreUserMonitor` and
  /// `monitorMitigation` are the isolated IGN_UMONITOR and MON_UMON_MITG
  /// samples of `IA32_MCU_OPT_CTRL`; each support word is nonzero exactly
  /// when architecture enumerates the corresponding control. The wait-control
  /// word must be zero, the supported ignore control must be one because
  /// disarmed user monitoring is the fail-closed handoff, and the supported
  /// mitigation control must be zero because that is the architectural
  /// default rather than the replaced kernel's cache-flush policy. Unsupported
  /// controls contribute exact zero padding. Unrelated microcode-option bits
  /// are platform/machine state outside this proof and are preserved by the
  /// trampoline rather than sampled here.
  public static func x64UserWaitControlNeutral(
    umwaitControl: UInt64,
    ignoreUserMonitor: UInt64, ignoreUserMonitorSupport: UInt64,
    monitorMitigation: UInt64, monitorMitigationSupport: UInt64
  ) -> Bool {
    umwaitControl == 0
      && (ignoreUserMonitorSupport == 0
        ? ignoreUserMonitor == 0 : ignoreUserMonitor == 1)
      && (monitorMitigationSupport == 0
        ? monitorMitigation == 0 : monitorMitigation == 0)
  }

  /// x64: whether inherited microcode side-channel mitigation control is
  /// neutral.
  ///
  /// `control` is the complete `IA32_MCU_OPT_CTRL` sample at the entered
  /// kernel's first instruction when at least one of the SRBDS, RTM
  /// development-mode, fill-buffer clear or gather-data sampling controls is
  /// enumerated, and exact zero padding when none exists. `support` is those
  /// four enumeration results compressed in ascending order: bit zero is
  /// SRBDS control support, bit one RTM development-mode control support,
  /// bit two fill-buffer clear control support and bit three gather-data
  /// sampling control support. CPUID.07H:EDX bit 9 enumerates the SRBDS
  /// control directly. The RTM result is the exact conjunction of
  /// `IA32_ARCH_CAPABILITIES` bit 7 (the TSX-control MSR), bit 8 absent
  /// (TAA susceptibility) and that leaf-seven SRBDS control; the two direct
  /// architectural-capability mitigation controls are bits 18 and 25. Only an
  /// enumerated control bit
  /// is ownership evidence in the mixed microcode register: control bit zero
  /// disables the SRBDS mitigation, bit one re-enables vulnerable TSX
  /// development mode, bit three disables VERW's fill-buffer clear and bit
  /// four disables the gather-data sampling mitigation. While any of them is
  /// set, the replacement machine still runs with side-channel policy
  /// published by the kernel being replaced. Clear is the fail-closed handoff
  /// in which the enumerated hardware mitigation is active; the entered
  /// kernel may relax it only after its own processor admission and
  /// speculation composition have run. The gather-data lock bit, unenumerated
  /// bit positions and unrelated microcode options are machine or platform
  /// state and remain outside this predicate. A locked implementation which
  /// cannot clear an enabled control bit therefore fails this proof rather
  /// than laundering the old kernel's policy into the next machine.
  public static func x64MicrocodeMitigationControlNeutral(
    control: UInt64, support: UInt64
  ) -> Bool {
    guard support < 16 else { return false }
    var controlledBits: UInt64 = 0
    if support & 1 != 0 { controlledBits |= 1 }
    if support & 2 != 0 { controlledBits |= 1 << 1 }
    if support & 4 != 0 { controlledBits |= 1 << 3 }
    if support & 8 != 0 { controlledBits |= 1 << 4 }
    return support == 0 ? control == 0 : control & controlledBits == 0
  }

  /// x64: whether inherited resource-control association is neutral.
  ///
  /// `association` is the complete `IA32_PQR_ASSOC` sample at the entered
  /// kernel's first instruction when either CPUID.07H:EBX bit 12 enumerates
  /// resource monitoring or bit 15 enumerates resource allocation, and exact
  /// zero padding when neither architectural surface exists. The register is
  /// the live association of this logical processor with a monitoring RMID
  /// and an allocation class of service. Any nonzero value is therefore the
  /// kernel being replaced still deciding how the replacement machine's first
  /// memory traffic is accounted and which cache or memory-bandwidth class it
  /// uses. Exact zero is the architectural reset handoff: the reserved
  /// default RMID and class, with no reserved-bit residue. Counter contents
  /// and resource capacity-mask banks are platform evidence and memory/cache
  /// policy composition rather than this per-logical-processor association;
  /// they remain outside this exact-zero predicate.
  public static func x64ResourceControlAssociationNeutral(association: UInt64) -> Bool {
    association == 0
  }

  /// x64: whether inherited resource-monitoring event selection is neutral.
  ///
  /// `selection` is the complete `IA32_QM_EVTSEL` sample at the entered
  /// kernel's first instruction when CPUID.07H:EBX bit 12 enumerates resource
  /// monitoring, and exact zero padding when that surface does not exist.
  /// The register is the live query cursor pairing an event identifier with
  /// an RMID for every later `IA32_QM_CTR` read. A nonzero residue would make
  /// the entered kernel's first counter read answer a monitoring question
  /// selected by the kernel being replaced. Exact zero is the architectural
  /// reset selection. The counter value itself is platform evidence rather
  /// than query composition and is outside this exact-zero predicate.
  public static func x64ResourceMonitorSelectionNeutral(selection: UInt64) -> Bool {
    selection == 0
  }

  /// x64: whether inherited ENQCMD process-address-space identity is neutral.
  ///
  /// `pasid` is the `IA32_PASID` sample at the entered kernel's first
  /// instruction where CPUID enumerates ENQCMD, and zero padding where it
  /// does not. The register's valid bit and twenty identifier bits are live
  /// per-thread addressing identity, not merely XSAVE frame layout. Zero is
  /// the architectural initial component state and means no PASID is valid
  /// until the entered kernel publishes one for a thread it owns.
  public static func x64PASIDStateNeutral(pasid: UInt64) -> Bool {
    pasid == 0
  }

  /// x64: whether inherited MPX supervisor bounds configuration is neutral.
  ///
  /// `boundsConfiguration` is the `IA32_BNDCFGS` sample at the entered
  /// kernel's first instruction where both the MPX instruction mechanism and
  /// its two user XSAVE components exist, and zero padding where the complete
  /// architectural contract does not. Enable, preserve and the upper address
  /// bits naming the supervisor bounds directory are privileged memory-naming
  /// control. Zero is the architectural reset handoff: the mechanism is
  /// disabled, preservation is not requested and no directory is named.
  public static func x64MPXSupervisorControlNeutral(boundsConfiguration: UInt64) -> Bool {
    boundsConfiguration == 0
  }

  /// x64: whether inherited MPX user bounds state is neutral.
  ///
  /// `boundRegistersOr` is the scalar OR reduction of the architectural
  /// 64-byte BNDREGS XSAVE component at the entered kernel's first
  /// instruction, covering BND0 through BND3. `boundsControlStatusOr` is the
  /// same reduction of the 64-byte BNDCSR component, covering BNDCFGU and
  /// BNDSTATUS. Both are zero-padded where the complete MPX instruction and
  /// component-pair contract does not exist, and both must be exactly zero.
  /// Zero is the architectural initial component state: no bound register
  /// carries a stopped thread's interval, user bounds lookup is disabled and
  /// no user bounds directory or status answer survives the machine being
  /// replaced.
  public static func x64MPXUserStateNeutral(
    boundRegistersOr: UInt64, boundsControlStatusOr: UInt64
  ) -> Bool {
    boundRegistersOr == 0 && boundsControlStatusOr == 0
  }

  /// x64: whether inherited hardware duty-cycle control is neutral.
  ///
  /// `packageControl` is the `IA32_PKG_HDC_CTL` sample and `threadControl`
  /// the `IA32_PM_CTL1` sample at the entered kernel's first instruction
  /// where CPUID enumerates the HDC base-register contract; both are zero
  /// padding where it does not. `hardwareDutyCycleSupport` is one exactly
  /// when the architectural contract exists. The package bit is ownership
  /// that can force logical processors into duty-cycled idle and must be
  /// zero, the architectural disabled handoff. The per-thread bit has
  /// architectural default value one, meaning this processor does not carry
  /// a stopped kernel's participation block. Together zero and one are the
  /// exact control-free handoff on a supporting machine: no replaced-kernel
  /// force-idle ownership remains active and no new power policy is invented
  /// for the entered kernel.
  public static func x64HardwareDutyCycleControlNeutral(
    packageControl: UInt64, threadControl: UInt64, hardwareDutyCycleSupport: UInt64
  ) -> Bool {
    hardwareDutyCycleSupport == 0
      ? packageControl == 0 && threadControl == 0
      : packageControl == 0 && threadControl == 1
  }

  /// x64: whether inherited hardware P-state request state is neutral.
  ///
  /// `request` is the `IA32_HWP_REQUEST` sample at the entered kernel's
  /// first instruction on a machine with the complete exact-proof contract
  /// (HWP base registers, the energy/performance-preference field and
  /// supervisor XSAVE component 16), and zero padding elsewhere.
  /// `hardwarePStateSupport` is nonzero exactly when that contract exists.
  /// On a supporting machine the sample must be `0x8000ff01`, the
  /// architectural initial component configuration: minimum performance one,
  /// maximum performance 0xff, autonomous desired performance zero and the
  /// balanced energy/performance preference 0x80. Anything else is a stopped
  /// kernel's local performance, quality-of-service or energy policy. The
  /// write-once HWP activation and fast-write mode, package request and
  /// notification surfaces are distinct machine composition and are
  /// deliberately outside this per-thread component predicate.
  public static func x64HardwarePStateRequestNeutral(
    request: UInt64, hardwarePStateSupport: UInt64
  ) -> Bool {
    hardwarePStateSupport == 0 ? request == 0 : request == 0x8000ff01
  }

  /// x64: whether hardware-P-state machine composition is neutral.
  ///
  /// The package request is shared cross-thread performance composition. On
  /// a machine with `IA32_HWP_REQUEST_PKG` and visible energy/performance
  /// preference semantics it must carry Tarwin's control-free autonomous handoff
  /// (`minimum=1`, `maximum=0xff`, `desired=0`, `EPP=0x80`); without that exact
  /// proof contract the unmeasured MSR must leave no sample residue. HWP
  /// notification enables must always be zero. This is deliberately narrower
  /// than power ownership as a whole: package-control polarity is the
  /// separate `x64HardwarePStateControlNeutral` surface, while
  /// `IA32_PM_ENABLE` and the fast-write enable remain write-once machine
  /// state rather than claims made by this predicate.
  public static func x64HardwarePStateMachineControlNeutral(
    packageRequest: UInt64, packageRequestSupport: UInt64, interruptEnable: UInt64
  ) -> Bool {
    let packageNeutral = packageRequestSupport == 0
      ? packageRequest == 0
      : packageRequest == 0x8000ff01
    return packageNeutral && interruptEnable == 0
  }

  /// x64: whether inherited hardware-P-state package-control polarity is
  /// neutral.
  ///
  /// `control` is the `IA32_HWP_CTL` sample at the entered kernel's first
  /// instruction where CPUID leaf six enumerates the MSR and HWP is enabled,
  /// and zero padding where either part of that access contract is absent.
  /// The low bit reverses the meaning of `IA32_HWP_REQUEST`'s package-control
  /// bit. Neutralising both request files does not erase that persistent
  /// routing ownership: after the entered kernel publishes its own request,
  /// a surviving polarity bit would still select the opposite thread/package
  /// composition from the architectural reset meaning. Zero is the
  /// architectural reset handoff. When HWP is disabled the MSR is
  /// inaccessible, but its content is still the reset state: the write-once
  /// HWP enable can never have been set since hardware reset in that case, so
  /// no software access can have changed the control.
  public static func x64HardwarePStateControlNeutral(control: UInt64) -> Bool {
    control == 0
  }

  /// x64: whether inherited hardware-P-state feedback is neutral.
  ///
  /// `status` is the complete `IA32_HWP_STATUS` sample at the entered
  /// kernel's first instruction where CPUID leaf six enumerates the HWP base
  /// registers, and exact zero padding where they do not exist. Its
  /// guaranteed/highest-performance-change, minimum-excursion and PECI
  /// entry/exit bits are the RWC0 software notification handshake for hints
  /// published before the handoff, not durable evidence of a hardware fault;
  /// IA32_THERM_STATUS retains the underlying thermal and electrical machine
  /// evidence. A survivor can also suppress or reshape later notification
  /// edges after the entered kernel publishes its own requests. Zero is the
  /// reset handoff for every feedback and reserved bit.
  public static func x64HardwarePStateFeedbackNeutral(status: UInt64) -> Bool {
    status == 0
  }

  /// x64: whether inherited energy/performance-bias control is neutral.
  ///
  /// `bias` is the `IA32_ENERGY_PERF_BIAS` sample at the entered kernel's
  /// first instruction where CPUID leaf six enumerates the architectural
  /// energy-performance-bias mechanism, and zero padding where it does not.
  /// The low policy bits are live per-logical-processor power and latency
  /// composition rather than a performance measurement. Hardware P-state
  /// request neutralisation does not cover this register: machines without
  /// HWP use it as their energy/performance preference, while machines with
  /// HWP can still carry the stopped kernel's dormant bias in the separate
  /// MSR. Zero is the architectural reset handoff; the entered kernel
  /// publishes a nonzero bias only after its own power composition exists.
  public static func x64EnergyPerformanceBiasNeutral(bias: UInt64) -> Bool {
    bias == 0
  }

  /// x64: whether inherited software clock-modulation control is neutral.
  ///
  /// `modulation` is the `IA32_CLOCK_MODULATION` sample at the entered kernel's
  /// first instruction where CPUID leaf one enumerates the onboard
  /// thermal-control and software clock-modulation MSR facility, and zero
  /// padding where that architectural contract does not exist. The enable
  /// and duty-cycle bits are live per-logical-processor
  /// power and scheduling composition: a nonzero surviving word can throttle
  /// the replacement machine before its power composition has run. Zero is
  /// the architectural disabled handoff. Thermal status is machine evidence
  /// rather than this ownership control.
  public static func x64ClockModulationControlNeutral(modulation: UInt64) -> Bool {
    modulation == 0
  }

  /// x64: whether inherited CPUID enumeration control is neutral.
  ///
  /// `miscEnable` is the complete `IA32_MISC_ENABLE` sample at the entered
  /// kernel's first instruction on GenuineIntel, and zero padding on a vendor
  /// without that architectural MSR contract. Only bit 22, LIMIT_CPUID, and
  /// bit 34, XD_DISABLE, are ownership evidence in the mixed architectural
  /// register: the other bits carry firmware and power composition outside
  /// this predicate. While LIMIT_CPUID is set, leaf-zero and leaf-input
  /// answers no longer enumerate the machine the trampoline and the entered
  /// kernel must prove. While XD_DISABLE is set, extended-leaf answers hide
  /// the no-execute capability whose protection contract x64 Tarwin requires.
  /// A machine admitted for the old Tarwin kernel necessarily had both bits
  /// clear, because otherwise its own CPUID admission could not have observed
  /// the mandatory feature leaves or enabled execute protection; clear is
  /// therefore both the boot-equivalent handoff and the only acceptable
  /// value. All other bits are ignored here rather than rewritten or demanded
  /// to be zero.
  public static func x64CPUIDEnumerationControlNeutral(miscEnable: UInt64) -> Bool {
    let featureVisibilityControls = (UInt64(1) << 22) | (UInt64(1) << 34)
    return miscEnable & featureVisibilityControls == 0
  }

  /// x64: whether inherited bus-lock violation control is neutral.
  ///
  /// `memoryControl` is the complete `MSR_MEMORY_CTRL` sample at the entered
  /// kernel's first instruction when at least one architectural bus-lock
  /// violation control exists, and exact zero padding when neither does.
  /// `splitLockSupport` is nonzero exactly where split-lock disable is
  /// enumerated through `IA32_CORE_CAPABILITIES` bit 5; `ucLockSupport` is
  /// nonzero exactly where UC-lock disable is enumerated either through
  /// `IA32_CORE_CAPABILITIES` bit 4 or architectural CPUID leaf 7 subleaf 2.
  /// Only the supported control bits are ownership evidence in the mixed
  /// model-specific register: unrelated implementation bits remain outside
  /// this predicate. Both supported controls must be clear. While either is
  /// set, locked accesses of the replacement machine still fault under the
  /// replaced kernel's bus-lock policy before the entered kernel has published
  /// its own execution composition; zero in each control is the reset handoff.
  public static func x64BusLockControlNeutral(
    memoryControl: UInt64, splitLockSupport: UInt64, ucLockSupport: UInt64
  ) -> Bool {
    if splitLockSupport == 0 && ucLockSupport == 0 { return memoryControl == 0 }
    var controls: UInt64 = 0
    if splitLockSupport != 0 { controls |= 1 << 29 }
    if ucLockSupport != 0 { controls |= 1 << 28 }
    return memoryControl & controls == 0
  }

  /// x64: whether inherited thermal interrupt generation control is neutral.
  ///
  /// `control` is the `IA32_THERM_INTERRUPT` sample at the entered kernel's
  /// first instruction where CPUID leaf six enumerates the digital thermal
  /// sensor facility, and `packageControl` is the
  /// `IA32_PACKAGE_THERM_INTERRUPT` sample where leaf six enumerates package
  /// thermal management; both are zero padding where the corresponding
  /// architectural contract does not exist, and both must be exactly zero.
  /// The enable bits are live interrupt-generation ownership rather than
  /// thermal policy residue: a surviving nonzero word means temperature
  /// transitions and threshold crossings of the replacement machine still
  /// generate delivery through the thermal LVT before the entered kernel
  /// owns either the generation control or the vector. Masking the LVT
  /// entry, as the device quiesce does, does not retract the generation
  /// control because the entered kernel reprograms the local vector table
  /// before it could have audited this MSR pair. Zero is the architectural
  /// reset handoff in both registers: no temperature transition or threshold
  /// crossing generates an interrupt. The thermal status registers are
  /// hardware evidence of real temperature events rather than ownership
  /// control and are deliberately outside this predicate.
  public static func x64ThermalInterruptControlNeutral(
    control: UInt64, packageControl: UInt64
  ) -> Bool {
    control == 0 && packageControl == 0
  }

  /// x64: whether inherited machine-check reporting control is neutral.
  ///
  /// `machineCheckSupport` is nonzero exactly when CPUID enumerates both the
  /// machine-check exception and architecture and the implementation's bank
  /// count is the valid one-through-thirty-two width Tarwin can name in the
  /// legacy MSR layout. `bankCount` is that width. `globalControl` is
  /// `IA32_MCG_CTL` where the capability says it exists, and zero padding
  /// otherwise. `controlOr` is the bitwise OR of every implemented bank's
  /// `IA32_MCi_CTL`; `correctedInterruptControlOr` is the OR of the
  /// corrected-machine-check-interrupt enable bit in every implemented
  /// `IA32_MCi_CTL2` when that control exists. The corrected-error threshold in
  /// the same registers is firmware machine composition rather than old-kernel
  /// delivery control and is deliberately excluded. `localMachineCheckControl`
  /// is Intel's `IA32_MCG_EXT_CTL` where LMCE capability and the locked
  /// firmware access contract both exist. `cr4Enable` is the entered CR4.MCE bit normalized to
  /// zero or one. Every control sample must be exactly zero.
  ///
  /// Zero closes reporting ownership without consuming hardware evidence:
  /// MCi_STATUS, MCi_ADDR and MCi_MISC are deliberately outside this predicate
  /// because they describe errors the entered kernel must still read and
  /// acknowledge. CTL/CTL2, global control, LMCE routing and CR4.MCE are
  /// different: they decide which later errors interrupt execution and where.
  /// Leaving them set would carry the replaced kernel's machine-check
  /// composition into a kernel that has not yet installed its #MC and CMCI
  /// ownership. Width is explicit because erasing or checking a fixed maximum
  /// bank count would touch nonexistent MSRs on narrower implementations.
  public static func x64MachineCheckControlNeutral(
    machineCheckSupport: UInt64, bankCount: UInt64,
    globalControl: UInt64, controlOr: UInt64,
    correctedInterruptSupport: UInt64, correctedInterruptControlOr: UInt64,
    localMachineCheckSupport: UInt64, localMachineCheckControl: UInt64,
    cr4Enable: UInt64
  ) -> Bool {
    guard machineCheckSupport <= 1, correctedInterruptSupport <= 1,
      localMachineCheckSupport <= 1, cr4Enable <= 1
    else { return false }
    if machineCheckSupport == 0 {
      return bankCount == 0 && globalControl == 0 && controlOr == 0
        && correctedInterruptSupport == 0 && correctedInterruptControlOr == 0
        && localMachineCheckSupport == 0 && localMachineCheckControl == 0
        && cr4Enable == 0
    }
    guard bankCount >= 1 && bankCount <= 32 else { return false }
    return globalControl == 0 && controlOr == 0 && correctedInterruptControlOr == 0
      && localMachineCheckControl == 0 && cr4Enable == 0
  }

  /// x64: whether inherited performance-monitor and statistical-profiling
  /// control is neutral.
  ///
  /// The samples are the architectural control surfaces Tarwin's x64 counter
  /// composition can leave active on the logical processor, with zero padding
  /// for the vendor or mechanism the machine does not implement. `fixedControl`
  /// is Intel's IA32_FIXED_CTR_CTRL, `globalControl` Intel's
  /// IA32_PERF_GLOBAL_CTRL or AMD's PerfMonV2 global control, and
  /// `eventSelectOr` the bitwise OR of every implemented general-counter event
  /// selector. All three must be zero: a surviving enable, interrupt,
  /// privilege or filter word is the replaced kernel's counting composition,
  /// and can deliver a performance interrupt into the entered kernel's first
  /// unmasked window. Counter values are outside the contract because they
  /// cannot count or interrupt once the controls are zero.
  ///
  /// `overflowStatus` is the machine's sticky overflow-status word and
  /// `overflowCounterMask` the bits the caller proved belong to implemented
  /// counters plus Intel's PEBS buffer-overflow bit where PEBS exists. The
  /// masked residue must be zero. Other status bits are outside the contract
  /// because they describe freeze or auxiliary mechanisms rather than the
  /// counter composition Tarwin owns. `pebsEnable`,
  /// `pebsDataConfiguration` and `debugStoreArea` are Intel's statistical
  /// memory-writing composition; `ibsOpControl` is AMD's operation-sampling
  /// control. They must be exactly zero. PEBS is especially not made neutral
  /// by stopping its counter: IA32_DS_AREA is the memory identity the assist
  /// would use again if a later partial composition enabled it, and its
  /// buffer overflow bit is sticky interrupt state. IBS sample data registers
  /// are read-only reports of an already tagged operation rather than
  /// composition, so they are outside the proof once the control word is
  /// closed. The trampoline stops counting before erasing these dormant
  /// statistical-profiling words, so no new record can be accepted while the
  /// ownership boundary is rewritten.
  public static func x64PerformanceMonitorNeutral(
    fixedControl: UInt64, globalControl: UInt64,
    overflowStatus: UInt64, overflowCounterMask: UInt64,
    eventSelectOr: UInt64, pebsEnable: UInt64,
    pebsDataConfiguration: UInt64, debugStoreArea: UInt64,
    ibsOpControl: UInt64
  ) -> Bool {
    fixedControl == 0 && globalControl == 0 && overflowStatus & overflowCounterMask == 0
      && eventSelectOr == 0 && pebsEnable == 0 && pebsDataConfiguration == 0
      && debugStoreArea == 0 && ibsOpControl == 0
  }

  /// x64: whether inherited branch-trace and architectural last-branch-record
  /// control is neutral.
  ///
  /// The samples are fixed-width entered-side evidence with zero padding for
  /// a vendor or feature surface the machine does not implement.
  /// `debugControl` is IA32_DEBUGCTL. It must be exactly zero: its LBR, BTF,
  /// TR, BTS, BTINT and CPL-filter bits are branch-trace generation, its
  /// freeze bits are performance-control coupling, and its bus-lock detection
  /// bit is supervisor execution policy of the replaced kernel. The copied
  /// trampoline closes this word before erasing the architectural debug-store
  /// area because BTS is a memory-writing tracer, not merely a register file.
  ///
  /// `lbrControl` is IA32_LBR_CTL, `lbrDepth` the value read from
  /// IA32_LBR_DEPTH, and `maximumDepth` the largest depth independently
  /// derived from CPUID leaf 1CH by the entered kernel. A machine without the
  /// architectural-LBR feature contributes zero in both depth words. On a
  /// machine with the feature the depth words must be equal, nonzero, a
  /// multiple of eight and at most the eight-bit CPUID bitmap's largest
  /// encodable depth of 64. Restoring the maximum is not an arbitrary policy:
  /// the architectural write to IA32_LBR_DEPTH is the operation that resets
  /// every record entry, and the maximum is the reset handoff.
  ///
  /// `lbrRecordOr` is the bitwise OR of the FROM, TO and INFO words of every
  /// implemented entry the entered kernel can read within the architectural
  /// MSR bank, and `lerRecordOr` the same reduction over IA32_LER_FROM_IP,
  /// IA32_LER_TO_IP and IA32_LER_INFO. Both must be zero. The depth write is
  /// architecturally specified to erase LBR entries but not the Last Event
  /// Record, so the latter is explicit rather than inferred. Non-architectural
  /// legacy model-specific LBR banks are not part of this fixed-width contract.
  public static func x64BranchRecordNeutral(
    debugControl: UInt64, lbrControl: UInt64,
    lbrDepth: UInt64, maximumDepth: UInt64,
    lbrRecordOr: UInt64, lerRecordOr: UInt64
  ) -> Bool {
    let depthNeutral: Bool
    if maximumDepth == 0 {
      depthNeutral = lbrDepth == 0
    } else {
      depthNeutral = lbrDepth == maximumDepth && maximumDepth & 7 == 0
        && maximumDepth >= 8 && maximumDepth <= 64
    }
    return debugControl == 0 && lbrControl == 0 && depthNeutral
      && lbrRecordOr == 0 && lerRecordOr == 0
  }

  /// x64: whether inherited Intel Processor Trace control is neutral.
  ///
  /// The samples are fixed-width entered-side evidence with zero padding where
  /// the machine has no Intel Processor Trace or no optional register surface.
  /// `control` is `IA32_RTIT_CTL`: one surviving enable, output-mode, packet,
  /// filter or trigger bit is execution/memory composition of the replaced
  /// kernel. `outputBase` and `outputMaskPointers` are the memory-output base
  /// and table/offset cursor, `cr3Match` the CR3 filter value and
  /// `addressFilterOr` the bitwise OR of every implemented address-range A/B
  /// pair and `triggerConfigOr` the bitwise OR of every implemented trigger
  /// configuration register. All composition must be zero. The output cursor
  /// is especially not mere register contents: it decides where asynchronous
  /// packet writes go if a later partial composition re-enables tracing. Its
  /// low seven bits are architecturally forced to one, so the implemented
  /// neutral cursor is exactly the reset value `0x7f`; zero remains valid
  /// only as fixed-width padding on a machine with no memory-output surface.
  ///
  /// `status` must have TriggerEn, sticky error, stopped, pending and
  /// byte-count state exactly zero. Those writable or architecturally
  /// deasserted bits belong to the machine boundary: leaving them behind
  /// could make the entered kernel mistake the replaced kernel's trace
  /// shutdown for its own first tracing composition. FilterEn and ContextEn
  /// are the two exceptions. They are processor-written dynamic indications,
  /// writes to them are ignored, and the architecture explicitly says they
  /// are not updated while TriggerEn is zero. After a genuinely active trace
  /// they can therefore remain set through the only safe disabling write;
  /// they cannot generate packets while TriggerEn is zero and are not
  /// composition the copied trampoline can erase. TriggerEn itself is not
  /// ignored: clearing TraceEn architecturally clears it.
  ///
  /// The copied trampoline clears control first because that disabling write
  /// serializes processor-trace registers and flushes accepted packets, then
  /// erases output, filtering and trigger composition before clearing every
  /// writable status bit.
  public static func x64ProcessorTraceControlNeutral(
    control: UInt64, status: UInt64, outputBase: UInt64,
    outputMaskPointers: UInt64, cr3Match: UInt64, addressFilterOr: UInt64,
    triggerConfigOr: UInt64
  ) -> Bool {
    control == 0 && (status & ~UInt64(3)) == 0 && outputBase == 0
      && (outputMaskPointers == 0 || outputMaskPointers == 0x7f)
      && cr3Match == 0 && addressFilterOr == 0 && triggerConfigOr == 0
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

  /// x64: whether inherited page-fault linear-address evidence is neutral.
  ///
  /// CR2 is the architectural linear-address evidence left by the most recent
  /// page fault. It is not execution control in the way IDTR or a debug
  /// enable is: the next page fault overwrites it. It is nevertheless machine
  /// evidence owned before replacement because it can name memory and the
  /// faulting composition of the kernel or stopped thread being replaced.
  /// Zero is the exact neutral boundary rather than a useful initial value;
  /// the entered kernel owns every later fault and never consumes an address
  /// left by the old machine. CR2 exists on every x64 processor admitted to
  /// long mode, so there is no optional-feature dimension.
  public static func x64PageFaultAddressNeutral(cr2: UInt64) -> Bool {
    cr2 == 0
  }

  /// x64: whether inherited task-priority interrupt control is neutral.
  ///
  /// CR8 is the processor's interrupt-priority acceptance mask. It is a
  /// control register of long mode rather than memory-mapped local-APIC
  /// device state: the same task-priority function is reached through the
  /// x2APIC MSR interface, but the CR8 interface exists on every x64
  /// processor admitted to long mode and is the architectural register
  /// tarboot hands over exactly zero. A nonzero inherited value would
  /// suppress delivery of lower-priority interrupts inside the entered
  /// kernel's first unmasked window even after that kernel published its
  /// own interrupt composition, so it is execution control of the machine
  /// being replaced rather than inert residue. Zero is the exact neutral
  /// boundary: with RFLAGS.IF clear and the null interrupt table installed
  /// no interrupt can deliver regardless, and when the entered kernel later
  /// unmasks its own composition no priority filtering the old kernel chose
  /// survives inside it. The upper sixty bits are architecturally reserved
  /// zero, so exact zero of the whole word is the correct contract and
  /// there is no optional-feature dimension.
  public static func x64TaskPriorityControlNeutral(cr8: UInt64) -> Bool {
    cr8 == 0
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

  /// x64: whether inherited compatibility-system-call and SYSENTER control
  /// is neutral.
  ///
  /// `cstar` is AMD's compatibility-mode SYSCALL target. Tarwin does not
  /// run compatibility-mode user processes, but on that vendor the register
  /// is still the replaced kernel's dormant entry-control state and is not
  /// made inert by the absence of such a process. On Intel compatibility-mode
  /// SYSCALL is not implemented, so the entered-side representation is zero
  /// padding rather than a read of a word that cannot control execution.
  /// Conversely the three SYSENTER words are Intel's code selector, stack
  /// pointer and entry instruction pointer where CPUID reports the SEP
  /// mechanism; AMD does not accept SYSENTER in long mode, so they are zero
  /// padding there and on machines without SEP. Clearing EFER.SCE does not
  /// cover either live surface: SCE governs SYSCALL, while SYSENTER has its
  /// own independent architectural entry and CSTAR is a separate target
  /// word. Every represented word must therefore be zero at the entered
  /// kernel's first instruction. Zero is fail-closed inert state, never an
  /// entry composition the kernel uses; it writes and validates its own
  /// complete user-entry state before user execution resumes.
  public static func x64SystemEntryControlNeutral(
    cstar: UInt64, sysenterCS: UInt64, sysenterESP: UInt64, sysenterEIP: UInt64
  ) -> Bool {
    cstar == 0 && sysenterCS == 0 && sysenterESP == 0 && sysenterEIP == 0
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

  /// x64: whether the inherited timestamp-counter adjustment is neutral.
  ///
  /// `adjust` is the `IA32_TSC_ADJUST` value at the entered kernel's first
  /// instruction where CPUID leaf 7 reports the mechanism, and zero where it
  /// does not. The adjustment is added to every timestamp-counter read on the
  /// logical processor. It is not device state owned by the step-3 quiesce:
  /// a nonzero residue silently changes the entered kernel's time base before
  /// its own clock composition can measure or correct it. Zero is the
  /// architectural reset handoff and the only acceptable value.
  public static func x64TscAdjustNeutral(adjust: UInt64) -> Bool {
    adjust == 0
  }

  /// x64: whether inherited timestamp-counter auxiliary identity is neutral.
  ///
  /// `aux` is the `IA32_TSC_AUX` value at the entered kernel's first
  /// instruction where CPUID reports RDTSCP or RDPID, and zero where neither
  /// mechanism exists. The word is returned with either instruction and is
  /// the kernel's processor-identity composition, not reset-independent
  /// information. The replaced kernel's numbering or session value must not
  /// answer for the entered kernel before that kernel publishes its own
  /// per-processor state.
  /// Zero is the architectural reset handoff and the only acceptable value.
  public static func x64TscAuxNeutral(aux: UInt64) -> Bool {
    aux == 0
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
  /// architectural addresses the new kernel validated. `senvcfg.CBIE`
  /// (bits 5 and 4), `CBCFE` (bit 6) and `CBZE` (bit 7) are user cache-block
  /// invalidate, clean/flush and zero access policy. Any nonzero value is
  /// the replaced kernel still exposing cache-maintenance instructions to a
  /// user population the entered kernel has not admitted. `senvcfg.FIOM`
  /// (bit 0) is the user-mode I/O-fence memory-ordering interpretation;
  /// it likewise cannot be inherited as dormant user device-access policy.
  /// `sstatus.SUM` (bit 18) is supervisor access to user memory, the same
  /// class of replaced access policy as aarch64 PAN and x64 SMAP; only
  /// a user-copy primitive may open it after the entered kernel installs its
  /// own state.
  /// `sstatus.MXR` (bit 19) changes execute-only memory into readable data
  /// memory, `sstatus.UBE` (bit 6) changes user memory endianness away from
  /// Tarwin's fixed little-endian rv64 contract where implemented.
  /// `sstatus.SPELP` (bit 23) is dormant expected-landing-pad state of the
  /// replaced kernel, and `sstatus.SDT` (bit 24) is its armed double-trap
  /// edge where Ssdbltrp is implemented. Disabling `senvcfg.LPE` does not
  /// erase SPELP: the bit becomes live again when the entered kernel
  /// republishes landing pads. A surviving SDT would instead make the first
  /// trap escalate to machine mode as a double trap rather than reach the
  /// replacement kernel's trap composition. Every one of those access,
  /// endianness, cache-maintenance access, memory-ordering, control-flow
  /// and trap-critical controls must be clear at the first entered
  /// instruction.
  ///
  /// The two `sstatus` vector-state fields are exact boot state rather than
  /// zero residue: FS and VS must both be Dirty (the mask `0x6600`) at
  /// entry. That is tarboot's rv64 handoff and the architecture entry's
  /// eager floating-point/vector contract. An Off, Initial or Clean field is
  /// either the replaced kernel's lazy-availability policy or unknown initial
  /// machine state; it is not made equivalent merely because no vector
  /// instruction has executed since the jump. Other `sstatus` bits remain
  /// outside this predicate because they are architectural mode or transient
  /// state owned elsewhere.
  public static func rv64Neutral(senvcfg: UInt64, sstatus: UInt64) -> Bool {
    senvcfg & (0xfd | 0x3_0000_0000) == 0 && sstatus & 0x18c0040 == 0
      && sstatus & 0x6600 == 0x6600
  }

  /// rv64: whether inherited scalar floating-point and vector lane state is
  /// neutral.
  ///
  /// `floatingPointOr` and `vectorOr` are OR reductions of every byte of
  /// f0...f31 and v0...v31 at the entered kernel's first instruction. The
  /// vector reduction covers the machine's complete architectural register
  /// width, not only the vector length selected by the stopped thread, so one
  /// surviving bit in either file leaves a nonzero reduction. `fcsr` is the
  /// scalar rounding/accrued-exception control word. `vectorType`,
  /// `vectorLength`, `vectorStart` and `vectorCSR` are the RVV control image
  /// at the same boundary. Every word must be exactly zero. Zero vtype is
  /// the valid e8m1, tail/mask-undisturbed reset form rather than an illegal
  /// setting, while zero length and start are the empty-vector cursor state
  /// of tarboot's initial machine image.
  ///
  /// The FS/VS Dirty fields proven by `rv64Neutral` are availability state,
  /// not data erasure. Even with those fields correct, the stopped user
  /// thread's scalar floating-point data, vector bytes and rounding or
  /// vector-control policy would otherwise cross the soft-reboot boundary and
  /// become observable in the entered kernel's first use of the mandatory
  /// units. No thread of the replaced machine survives whose lane that state
  /// could still belong to.
  public static func rv64FloatingPointVectorStateNeutral(
    floatingPointOr: UInt64, fcsr: UInt64, vectorOr: UInt64,
    vectorType: UInt64, vectorLength: UInt64, vectorStart: UInt64, vectorCSR: UInt64
  ) -> Bool {
    floatingPointOr == 0 && fcsr == 0 && vectorOr == 0 && vectorType == 0
      && vectorLength == 0 && vectorStart == 0 && vectorCSR == 0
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

  /// rv64: whether inherited supervisor scratch ownership is neutral.
  ///
  /// `sscratch` is the value at the first instruction of the entered kernel
  /// and must be exactly zero. Tarwin's rv64 trap-entry contract is that
  /// `tp` names the pinned per-CPU block while `sscratch` is zero whenever
  /// kernel text can trap; the same register carries that per-CPU identity
  /// only while a user thread is running. A nonzero inherited word is
  /// therefore not inert scratch data: it names memory of the machine being
  /// replaced and decides how the first later trap entry exchanges kernel
  /// and user context. Clearing `stvec` prevents immediate transfer through
  /// the old vector but does not erase this dormant ownership, which would
  /// become live again when the entered kernel installed its own vector.
  /// Zero is the kernel-mode handoff invariant; the entered kernel publishes
  /// a nonzero user-transition value only for a thread and per-CPU block it
  /// owns.
  public static func rv64SupervisorScratchNeutral(sscratch: UInt64) -> Bool {
    sscratch == 0
  }

  /// rv64: whether inherited live supervisor trap-frame evidence is neutral.
  ///
  /// `sepc`, `scause` and `stval` are the values at the first instruction of
  /// the entered kernel, and every word must be exactly zero. These registers
  /// do not choose the next trap the way `stvec` does, but neither are they
  /// inert scratch data: until another trap overwrites them they still name
  /// the interrupted instruction, its interrupt/exception cause and the
  /// address or instruction evidence attributed to it. That attribution can
  /// belong to the kernel being replaced or to a thread stopped with it, and
  /// it can become observable through the first diagnostic or trap path that
  /// reads machine state before a new exception has occurred.
  ///
  /// Exact zero is the boot-equivalent boundary because no trap of the
  /// entered kernel has occurred yet. The first later exception or interrupt
  /// publishes all three words through the replacement kernel's own trap
  /// composition; no legitimate initial frame can be inherited from the
  /// machine being replaced.
  public static func rv64SupervisorTrapFrameNeutral(
    sepc: UInt64, scause: UInt64, stval: UInt64
  ) -> Bool {
    sepc == 0 && scause == 0 && stval == 0
  }

  /// rv64: whether inherited supervisor countdown-timer ownership is neutral.
  ///
  /// `stimecmp` is the value at the first instruction of the entered kernel
  /// and must be exactly `UInt64.max`. Sstc has no separate countdown enable
  /// bit: an inherited compare is the replaced kernel's deadline choice and
  /// becomes live again if a later timer interrupt is enabled before the
  /// replacement publishes its own timer composition. Masking `sie` prevents
  /// immediate delivery but does not erase the cursor. Zero is not neutral:
  /// once the time counter has advanced it is itself an already reached
  /// compare. The maximum unsigned word is the architecture's fail-closed
  /// cursor and the same disarmed state as the kernel timer composition;
  /// the entered kernel programs and owns every later deadline before
  /// enabling timer delivery. The dormant virtual-machine cursor `vstimecmp`
  /// is separate guest state and remains part of `rv64GuestSystemStateNeutral`.
  public static func rv64SupervisorTimerNeutral(stimecmp: UInt64) -> Bool {
    stimecmp == UInt64.max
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
  /// The static stream contains one iteration of each overwrite loop, one
  /// iteration of each IMSIC array loop and one unreachable return landing
  /// pad. Every dynamic predictor iteration retires its jump or call,
  /// decrement and loop branch. Relative to the static count, the
  /// branch-history loop therefore adds `3 * (branchHistoryIterations - 1)`;
  /// the return loop executes `3 * returnStackDepth` instructions while its
  /// four static instructions include the never-executed landing pad. For the
  /// trampoline's two nonzero predictor loops the dynamic count is
  /// consequently the copied count plus
  /// `3 * (branchHistoryIterations + returnStackDepth) - 7`. Each IMSIC array
  /// loop retires five instructions per implemented 64-bit bank. Their two
  /// static iterations are already in the copied count, so
  /// `interruptBanks` (one through thirty-two, derived from the
  /// firmware-attested last identity) adds `10 * (interruptBanks - 1)`.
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
    branchHistoryIterations: UInt16, returnStackDepth: UInt16, interruptBanks: UInt16
  ) -> Bool {
    guard branchHistoryIterations != 0, returnStackDepth != 0,
      interruptBanks >= 1 && interruptBanks <= 32
    else { return false }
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
    let interruptExtra = 10 * (UInt64(interruptBanks) - 1)
    guard expected <= UInt64.max - interruptExtra else { return false }
    expected += interruptExtra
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
  /// guest-external-interrupt and time-delta controls must all be zero. The
  /// dormant virtual-supervisor register bank is separate machine composition
  /// proved by `rv64GuestSystemStateNeutral`. There is no `htvec`:
  /// hypervisor-host traps use `stvec`, whose fail-closed neutrality is proven
  /// separately by `rv64TrapControlNeutral`.
  public static func rv64HypervisorControlNeutral(
    hstatus: UInt64, hgatp: UInt64, hedeleg: UInt64, hideleg: UInt64, hvip: UInt64,
    hie: UInt64, hcounteren: UInt64, henvcfg: UInt64, hgeie: UInt64, htimedelta: UInt64
  ) -> Bool {
    hstatus == UInt64(2) << 32 && hgatp == 0 && hedeleg == 0 && hideleg == 0 && hvip == 0
      && hie == 0 && hcounteren == 0 && henvcfg == 0 && hgeie == 0 && htimedelta == 0
  }

  /// rv64: whether inherited live hypervisor scratch ownership is neutral.
  ///
  /// `hscratch` is the value at the first instruction of the entered kernel
  /// and must be exactly zero. It is not another hypervisor enable or
  /// evidence word: it is the context-exchange ownership word a hypervisor
  /// trap handler uses to exchange machine context. A residue still names
  /// memory of the machine being replaced and becomes live again with the
  /// first hypervisor trap after entry. The entered kernel has published no
  /// hypervisor trap composition, so exact zero is the boot-equivalent
  /// boundary until it installs its own context ownership.
  public static func rv64HypervisorScratchNeutral(hscratch: UInt64) -> Bool {
    hscratch == 0
  }

  /// rv64: whether inherited AIA virtual interrupt enables contain no
  /// writable residue.
  ///
  /// `hvien` is the value at the first instruction of the entered kernel,
  /// after the trampoline has written zero. `fixedOnes` is the value obtained
  /// by that kernel before installing interrupt composition when it writes
  /// all ones to `hvien`, writes zero again, reads the result and restores
  /// the dormant `vsie` bank to zero. The two words must be exactly equal.
  ///
  /// The AIA permits individual enable bits for interrupts 13 through 63 to
  /// be writable, read-only zero or read-only one. A one in the entered
  /// sample is therefore not automatically residue: it may be fixed hardware
  /// policy the architecture forbids software from clearing. The rediscovery
  /// write-read sequence separates the cases without trusting the replaced
  /// kernel. A writable one left by the replaced hypervisor disappears from
  /// `fixedOnes`, while a fixed one remains in both words. Exact equality is
  /// the boot-equivalent boundary: every writable enable is clear and every
  /// surviving one is hardware policy rather than replaced-kernel ownership.
  /// The proof is run with `hvip` already zero and before any virtual machine
  /// is published, so the transient all-ones write cannot inject an interrupt;
  /// it can make independent `vsie` bits unspecified, which is why the proof
  /// contract includes restoring that dormant bank to zero.
  public static func rv64VirtualInterruptEnableNeutral(
    hvien: UInt64, fixedOnes: UInt64
  ) -> Bool {
    hvien == fixedOnes
  }

  /// rv64: whether inherited AIA virtual interrupt control and priority
  /// policy is neutral.
  ///
  /// The three samples are `hvictl`, `hviprio1` and `hviprio2` at the first
  /// instruction of the entered kernel, and every word must be exactly zero.
  /// `hvictl` is the AIA's virtual trap-injection control: a nonzero VTI,
  /// interrupt identity, default-priority or priority-mode field is the
  /// replaced hypervisor's policy over a later guest's trap and interrupt
  /// composition, not state erased by clearing the pending or enable files.
  /// `hviprio1` and `hviprio2` are the hardware priority bytes for the
  /// major-interrupt subset. Zero is representable in every byte whether the
  /// field is writable or read-only zero, and no priority policy of the
  /// replaced kernel may survive for a virtual machine it did not publish.
  /// `hvien` is deliberately outside this exact predicate because the AIA
  /// permits individual enable bits to be read-only one; separating fixed
  /// hardware policy from writable residue requires machine evidence this
  /// three-word proof does not represent.
  public static func rv64VirtualInterruptControlNeutral(
    hvictl: UInt64, hviprio1: UInt64, hviprio2: UInt64
  ) -> Bool {
    hvictl == 0 && hviprio1 == 0 && hviprio2 == 0
  }

  /// rv64: whether inherited live hypervisor trap-specific evidence is neutral.
  ///
  /// `htval` and `htinst` are the values at the first instruction of the
  /// entered kernel, and both must be exactly zero. They are the hypervisor
  /// extension's additional trap-evidence words beside the live supervisor
  /// frame: `htval` can still name guest memory or a faulting access of the
  /// machine being replaced, while `htinst` can carry its trapped-instruction
  /// evidence. Closing delegation, interrupt and translation control does not
  /// erase either attribution, and neither register belongs to the dormant
  /// virtual-supervisor bank proved separately.
  ///
  /// Exact zero is the boot-equivalent boundary because no hypervisor trap of
  /// the entered kernel has occurred. The first later trap publishes these
  /// words through the replacement kernel's own hypervisor composition; no
  /// legitimate initial evidence can be inherited from the machine being
  /// replaced.
  public static func rv64HypervisorTrapEvidenceNeutral(htval: UInt64, htinst: UInt64) -> Bool {
    htval == 0 && htinst == 0
  }

  /// rv64: whether the inherited dormant virtual-supervisor system register
  /// bank is exactly the architectural reset image.
  ///
  /// These eleven samples are the entered kernel's first-instruction
  /// `vsstatus`, `vsie`, `vstvec`, `vsscratch`, `vsepc`, `vscause`, `vstval`,
  /// `vsip`, `vsatp`, `vstimecmp` and `vsiselect` values. Hypervisor quiesce
  /// stopping the last vCPU does not erase the physical register bank: the
  /// trap vector and frame words choose or describe a later guest's first
  /// exception, the scratch word is its context-exchange ownership, `vsatp`
  /// names its first-stage root and ASID, the interrupt pair is enable and
  /// pending composition, the timer compare is a live cursor once a later
  /// virtual machine is published and `vsiselect` is the cursor deciding
  /// which indirect interrupt-file register a later `vsireg` access names.
  /// The exact boundary is therefore the architectural reset image used for a
  /// new rv64 vCPU: `vsstatus` carries only UXL = 2 (a 64-bit virtual user),
  /// translation is Bare, no trap, interrupt or timer residue survives and
  /// every other word is zero. Zero in `vsiselect` selects no indirect
  /// interrupt-file register, so no replaced-kernel cursor can reinterpret the
  /// first later `vsireg` access. `htimedelta` is hypervisor policy rather
  /// than a VS bank register and remains part of
  /// `rv64HypervisorControlNeutral`.
  public static func rv64GuestSystemStateNeutral(
    vsstatus: UInt64, vsie: UInt64, vstvec: UInt64, vsscratch: UInt64,
    vsepc: UInt64, vscause: UInt64, vstval: UInt64, vsip: UInt64,
    vsatp: UInt64, vstimecmp: UInt64, vsiselect: UInt64
  ) -> Bool {
    vsstatus == UInt64(2) << 32 && vsie == 0 && vstvec == 0 && vsscratch == 0
      && vsepc == 0 && vscause == 0 && vstval == 0 && vsip == 0 && vsatp == 0
      && vstimecmp == 0 && vsiselect == 0
  }

  /// rv64: whether inherited supervisor and hypervisor state-enable control is
  /// neutral.
  ///
  /// The eight samples are `sstateen0` through `sstateen3` and `hstateen0`
  /// through `hstateen3` at the entered kernel's first instruction, in that
  /// order, and every word must be exactly zero. The supervisor registers are
  /// the user boundary of Smstateen/Ssstateen: a nonzero bit can expose custom
  /// state, Zcmt `jvt` or future extension state which has no `sstatus` XS
  /// field and which Tarwin does not context-switch. The hypervisor registers
  /// are the same access boundary for a later guest composition. Zero is the
  /// fail-closed reset contract proved by every rv64 kernel hart entry; the
  /// entered kernel republishes any guest state-enable policy only with the
  /// rest of its hypervisor composition.
  ///
  /// Unconditional access is correct for the soft-reboot boundary because the
  /// admitted rv64 machine profile already requires the state-enable CSRs:
  /// the kernel being replaced could not have passed its own hart entry on a
  /// machine where these accesses trap.
  public static func rv64StateEnableControlNeutral(
    sstateen0: UInt64, sstateen1: UInt64, sstateen2: UInt64, sstateen3: UInt64,
    hstateen0: UInt64, hstateen1: UInt64, hstateen2: UInt64, hstateen3: UInt64
  ) -> Bool {
    sstateen0 == 0 && sstateen1 == 0 && sstateen2 == 0 && sstateen3 == 0
      && hstateen0 == 0 && hstateen1 == 0 && hstateen2 == 0 && hstateen3 == 0
  }

  /// rv64: whether inherited supervisor IMSIC interrupt-file state is neutral.
  ///
  /// `delivery` is EIDELIVERY and `threshold` is EITHRESHOLD at the entered
  /// kernel's first instruction. Delivery must be zero and threshold exactly
  /// one. Zero delivery is the fail-closed boundary even though the
  /// architecture permits an implementation-specific reset value or the
  /// optional direct-APLIC value: the entered kernel opens delivery itself
  /// only after publishing its IPI and device-interrupt composition.
  /// Threshold one is the architectural disabled-threshold state because
  /// implemented identities begin at one and a nonzero threshold admits only
  /// lower identities. It remains closed even on a WARL implementation that
  /// cannot hold delivery at zero; zero would instead open the priority
  /// window and would be boot policy rather than fail-closed neutral state.
  ///
  /// `pendingOr` is the bitwise OR of the implemented even rv64 EIP banks and
  /// `enableOr` the same reduction over the implemented EIE banks. The number
  /// of implemented banks is firmware-attested machine width rather than file
  /// state, so it is not an operand of this neutral-state predicate. Both
  /// reductions must be zero: an enabled identity is dormant interrupt policy
  /// of the replaced kernel, while a pending edge is an unclaimed message
  /// whose attribution belongs to the machine being replaced. The indirect
  /// selector is not file contents, but it is still control of the indirect
  /// window: it decides which register the next `sireg` access names. It is
  /// therefore sampled as `selector` and must be exactly zero, selecting no
  /// interrupt-file register until the entered kernel publishes a cursor of
  /// its own. A residue could otherwise reinterpret the first indirect access
  /// as state of the machine being replaced.
  public static func rv64InterruptFileNeutral(
    delivery: UInt64, threshold: UInt64, pendingOr: UInt64, enableOr: UInt64,
    selector: UInt64
  ) -> Bool {
    delivery == 0 && threshold == 1 && pendingOr == 0 && enableOr == 0 && selector == 0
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
