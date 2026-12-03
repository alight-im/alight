import KCore

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_daif_mask") private func daifMask() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_daif_read") private func daifRead() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_daif_write") private func daifWrite(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_percpu_base") private func readPerCPUBase() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_percpu_base") private func writePerCPUBase(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_mpidr") private func readMPIDR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cntfrq") private func readCNTFRQ() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cntvct") private func readCNTVCT() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cntpct") private func readCNTPCT() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cnthctl") private func readCNTHCTL() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_cnthctl") private func writeCNTHCTL(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cntvoff") private func readCNTVOFF() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_cntvoff") private func writeCNTVOFF(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cnthp_ctl") private func readCNTHPControl() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_cnthp_ctl") private func writeCNTHPControl(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cnthp_cval") private func readCNTHPCompare() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_cnthp_cval") private func writeCNTHPCompare(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_cnthp_tval") private func writeCNTHPTimerValue(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_rndr_checked") private func readRNDRChecked(_ out: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_rndrrs_checked") private func readRNDRRSChecked(_ out: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_id_registers") private func readIDRegisters(_ out: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_hcr") private func readHCR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_hcr") private func writeHCR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cptr") private func readCPTR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_cptr") private func writeCPTR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_cpacr") private func readCPACR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_cpacr") private func writeCPACR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_zcr") private func readZCR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_zcr") private func writeZCR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_smcr") private func readSMCR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_smcr") private func writeSMCR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_sctlr") private func readSCTLR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_sctlr") private func writeSCTLR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_tcr") private func readTCR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_tcr") private func writeTCR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_mair") private func writeMAIR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_ttbr0") private func readTTBR0() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_ttbr0") private func writeTTBR0(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_ttbr1") private func readTTBR1() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_ttbr1") private func writeTTBR1(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_enable_translation") private func enableTranslation(
    _ transitionRoot: UInt64, _ kernelRoot: UInt64, _ tcr: UInt64, _ mair: UInt64,
    _ sctlr: UInt64, _ continuation: UInt64, _ stackTop: UInt64, _ argument: UInt64
  ) -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_enable_translation_start_address")
  private func enableTranslationStart() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_enable_translation_end_address")
  private func enableTranslationEnd() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_retire_transition_root") private func retireTransitionRoot(
    _ lowerRoot: UInt64, _ kernelRoot: UInt64
  ) -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_tcr2") private func readTCR2() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_tcr2") private func writeTCR2(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_pir") private func readPIR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_pir") private func writePIR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_pire0") private func readPIRE0() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_pire0") private func writePIRE0(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_por") private func readPOR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_por") private func writePOR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_set_pan") private func setPAN()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_gcscr") private func readGCSCR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_gcscr") private func writeGCSCR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_gcscre0") private func readGCSCRE0() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_gcscre0") private func writeGCSCRE0(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_gcspr") private func readGCSPR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_gcspr") private func writeGCSPR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_gcsb_dsync") private func gcsbDSync()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_tlbi") private func tlbi(_ op: UInt64, _ operand: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_wfi") private func waitForInterrupt()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_sev") private func sendEvent()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pause") private func pause()

  /// Mask debug exceptions, SError, IRQ and FIQ, returning the previous DAIF.
  /// The returned token is the only correct restore value for nested masking.
  @_semantics("tarwin.context.any")
  public func armMaskArchitectedExceptions() -> UInt64 { daifMask() }
  @_semantics("tarwin.context.any")
  public func armArchitectedExceptionMask() -> UInt64 { daifRead() }

  /// Restore a token returned by `armMaskArchitectedExceptions`.  Callers must
  /// not invent a DAIF value: user-visible interrupt state is in SPSR, not here.
  @_semantics("tarwin.context.any")
  public func armRestoreArchitectedExceptionMask(_ token: UInt64) { daifWrite(token) }

  /// TPIDR_EL1 is the kernel per-CPU base.  Offset zero publishes the aligned
  /// exception-stack top and offset eight the entry-owned nesting count.
  @_semantics("tarwin.context.any")
  public func armPerCPUBase() -> UInt64 { readPerCPUBase() }

  /// Install the aligned per-CPU block for this CPU.  The caller owns the block,
  /// keeps it pinned and private, initializes its exception-control words before
  /// vectors are installed, and never aliases user or DMA memory.
  @_semantics("tarwin.context.any")
  public func armInstallPerCPUBase(_ base: UInt64) -> Bool {
    guard base != 0, base & 15 == 0 else { return false }
    writePerCPUBase(base)
    return readPerCPUBase() == base
  }

  // Invariant: The caller of these `@unsafe` functions vouches that TPIDR_EL1
  // holds this CPU's installed block, whose first variable is the control
  // words (`ArmPerCPUSection.control`, byte zero of every block), pinned
  // private kernel memory, and that the thread cannot move to another CPU
  // between the read of the base and the access (it runs in an exception or
  // with interrupts masked). The base is 16-byte aligned, so the variable is
  // inside the block and aligned.
  @_semantics("tarwin.context.any")
  private func currentPerCPUControl() -> UnsafeMutablePointer<ArmPerCPUControl>? {
    unsafe UnsafeMutablePointer<ArmPerCPUControl>(bitPattern: UInt(readPerCPUBase()))
  }

  /// Ask the exception exit path to run `tarwin_aarch64_thread_work` on the
  /// current thread's kernel stack before this CPU next returns to user code
  /// or to kernel code that had IRQs unmasked (Tarwin §12.9). The dispatcher
  /// calls this for work that cannot run on the per-CPU exception stack: a
  /// reschedule an interrupt made due, a system call or a fault that may sleep.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `currentPerCPUControl` needs: TPIDR_EL1 holds this CPU's control block and
  // the thread cannot change CPU during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func armRequestThreadWork() {
    unsafe currentPerCPUControl()?.pointee.threadWork = 1
  }

  /// Take this CPU's thread-work request: true when one was pending. The
  /// thread-work function calls it with interrupts masked before it looks for
  /// work, so a request made afterwards is seen by the next exception exit.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `currentPerCPUControl` needs: TPIDR_EL1 holds this CPU's control block and
  // the thread cannot change CPU during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func armTakeThreadWork() -> Bool {
    guard let control = unsafe currentPerCPUControl() else { return false }
    let pending = unsafe control.pointee.threadWork != 0
    unsafe control.pointee.threadWork = 0
    return pending
  }

  /// Publish the kernel stack top of the thread this CPU now runs. The
  /// scheduler calls it with interrupts masked at every thread switch, before
  /// the incoming thread can return to user code: thread work for a frame
  /// taken from user code continues on this stack.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `currentPerCPUControl` needs: TPIDR_EL1 holds this CPU's control block and
  // the thread cannot change CPU during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func armPublishThreadStackTop(_ stackTop: UInt64) -> Bool {
    guard ArmMachineContextLayout.validStackTop(stackTop),
      let control = unsafe currentPerCPUControl()
    else { return false }
    unsafe control.pointee.threadStackTop = stackTop
    return true
  }

  @_semantics("tarwin.context.any")
  public func armProcessorAffinity() -> UInt64 { readMPIDR() }
  @_semantics("tarwin.context.any")
  public func armCounterFrequency() -> UInt64 { readCNTFRQ() }
  @_semantics("tarwin.context.any")
  public func armVirtualCounter() -> UInt64 { readCNTVCT() }

  /// Physical counter used as host monotonic time evidence. In the fixed
  /// E2H+TGE host regime direct CNTVCT reads use this same time base: the
  /// guest-virtualization offset is not applied to host or process counter
  /// reads. The deadline timer itself is the EL2 physical CNTHP timer, not an
  /// EL1 timer owned by a guest or lower-level runtime.
  @_semantics("tarwin.context.any")
  public func armPhysicalCounter() -> UInt64 { readCNTPCT() }

  /// The EL0 counter/timer grants currently published for the fixed host
  /// regime. Only the owned access field is reported; optional virtualization
  /// controls in the rest of CNTHCTL_EL2 are not user-counter evidence.
  @_semantics("tarwin.context.any")
  public func armUserCounterAccess() -> ArmUserCounterAccess {
    ArmUserCounterAccess(rawValue: readCNTHCTL() & ArmUserCounterAccess.validBits)
  }

  /// Replace exactly the EL0 counter/timer access field of CNTHCTL_EL2,
  /// preserving every other control. Returns false without changing machine
  /// state when the requested grant carries a bit outside the owned field, or
  /// when the readback does not prove the exact complete write.
  @_semantics("tarwin.context.any")
  public func armPublishUserCounterAccess(_ access: ArmUserCounterAccess) -> Bool {
    guard let write = armCounterControlWriteValue(current: readCNTHCTL(), access: access)
    else { return false }
    writeCNTHCTL(write)
    return readCNTHCTL() == write
  }

  /// The exact CNTVOFF_EL2 evidence. In the fixed E2H+TGE host regime the
  /// offset does not apply to direct host or process counter reads; it is
  /// owned machine state rather than a §17.1 zero-offset prerequisite.
  @_semantics("tarwin.context.any")
  public func armVirtualCounterOffset() -> ArmVirtualCounterOffset {
    ArmVirtualCounterOffset(rawValue: readCNTVOFF())
  }

  /// Publish an exact virtual-counter offset and prove it by readback. Every
  /// bit pattern is architecturally valid; whether the machine may carry one
  /// for nested or lower-level virtualization policy belongs to the caller.
  @_semantics("tarwin.context.any")
  public func armPublishVirtualCounterOffset(_ offset: ArmVirtualCounterOffset) -> Bool {
    writeCNTVOFF(offset.rawValue)
    return readCNTVOFF() == offset.rawValue
  }

  @_semantics("tarwin.context.any")
  public func armEL2PhysicalTimerControl() -> UInt64 { readCNTHPControl() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2PhysicalTimerControl(_ control: ArmEL2PhysicalTimerControl) {
    writeCNTHPControl(control.rawValue)
  }
  @_semantics("tarwin.context.any")
  public func armEL2PhysicalTimerCompare() -> UInt64 { readCNTHPCompare() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2PhysicalTimerCompare(_ value: UInt64) { writeCNTHPCompare(value) }
  @_semantics("tarwin.context.any")
  public func armWriteEL2PhysicalTimerValue(_ value: UInt64) { writeCNTHPTimerValue(value) }

  /// Read one FEAT_RNG output word into caller-owned aligned storage.
  /// Returns false for the architecture's transient failure indication and
  /// leaves the output word unchanged. The boolean is mandatory evidence:
  /// RNDR/RNDRRS encode success in NZCV and do not reserve a value in the
  /// random word itself. Use requires machine-wide RNG proof in
  /// `ArmProcessorSetFeatures`; the primitives deliberately perform no
  /// probing because the register encodings are absent before the feature.
  @_semantics("tarwin.context.any")
  @unsafe public func armHardwareRandomWord(
    into word: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard UInt(bitPattern: word) & 7 == 0 else { return false }
    return readRNDRChecked(UInt64(UInt(bitPattern: word))) != 0
  }

  /// Read one freshly reseeded FEAT_RNG output word. This is the entropy
  /// primitive for seed material; ordinary RNDR output is a conditioned DRBG
  /// word and is not equivalent evidence for reseeding another generator.
  @_semantics("tarwin.context.any")
  @unsafe public func armHardwareRandomReseededWord(
    into word: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard UInt(bitPattern: word) & 7 == 0 else { return false }
    return readRNDRRSChecked(UInt64(UInt(bitPattern: word))) != 0
  }

  /// Fill at least seventeen words in the exact order consumed by
  /// `ArmProcessorFeatures`.  The caller owns pinned writable kernel memory;
  /// the primitive performs no allocation and never treats input as a pointer.
  /// Seventeen words are mandatory because feature admission includes the
  /// optional PFR2/ZFR0/SMFR0/MMFR3/MMFR4 evidence as zero when absent.
  @_semantics("tarwin.context.any")
  @unsafe public func armReadProcessorIDRegisters(
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard words.count >= 17, let base = words.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return false }
    readIDRegisters(UInt64(UInt(bitPattern: base)))
    return true
  }

  /// Raw EL2 control-register access.  Swift composition constructs complete
  /// architected values from feature evidence before calling these; the
  /// primitives deliberately do not merge caller bits with unknown firmware
  /// state or pretend that a write ignored by hardware succeeded.
  @_semantics("tarwin.context.any")
  public func armReadHypervisorControl() -> UInt64 { readHCR() }
  @_semantics("tarwin.context.any")
  public func armWriteHypervisorControl(_ value: UInt64) { writeHCR(value) }
  @_semantics("tarwin.context.any")
  public func armReadEL2CoprocessorControl() -> UInt64 { readCPTR() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2CoprocessorControl(_ value: UInt64) { writeCPTR(value) }

  /// CPACR_EL1 is the per-user lower-EL floating-point/SVE/SME trap control.
  /// Construct values with the exact CPACR helpers in LazyVectorControl.swift;
  /// do not use CPTR_EL2 as a substitute in the VHE host regime.
  @_semantics("tarwin.context.any")
  public func armReadUserCoprocessorAccessControl() -> UInt64 { readCPACR() }
  @_semantics("tarwin.context.any")
  public func armWriteUserCoprocessorAccessControl(_ value: UInt64) { writeCPACR(value) }

  /// Host scalable-vector-length controls, valid only after the matching
  /// machine-wide SVE/SME feature evidence. Construct lengths with
  /// `armZCREL2Value` and `armSMCREL2Value`; raw access does not prove the
  /// feature or constrain a value to the implementation.
  @_semantics("tarwin.context.any")
  public func armReadSVEVectorLengthControl() -> UInt64 { readZCR() }
  @_semantics("tarwin.context.any")
  public func armWriteSVEVectorLengthControl(_ value: UInt64) { writeZCR(value) }
  @_semantics("tarwin.context.any")
  public func armReadSMEVectorLengthControl() -> UInt64 { readSMCR() }
  @_semantics("tarwin.context.any")
  public func armWriteSMEVectorLengthControl(_ value: UInt64) { writeSMCR(value) }
  @_semantics("tarwin.context.any")
  public func armReadEL2SystemControl() -> UInt64 { readSCTLR() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2SystemControl(_ value: UInt64) { writeSCTLR(value) }
  @_semantics("tarwin.context.any")
  public func armReadEL2TranslationControl() -> UInt64 { readTCR() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2TranslationControl(_ value: UInt64) { writeTCR(value) }
  @_semantics("tarwin.context.any")
  public func armWriteEL2MemoryAttributes(_ value: UInt64) { writeMAIR(value) }

  /// Initial translation-root installation. The composition uses these once
  /// before enabling the MMU; after publication, live user-root replacement
  /// must use the witness-checked tagged switch primitives in RootSwitch.
  @_semantics("tarwin.context.any")
  public func armReadUserTranslationRootRegister() -> UInt64 { readTTBR0() }
  @_semantics("tarwin.context.any")
  public func armWriteUserTranslationRootRegister(_ value: UInt64) { writeTTBR0(value) }
  @_semantics("tarwin.context.any")
  public func armReadKernelTranslationRootRegister() -> UInt64 { readTTBR1() }
  @_semantics("tarwin.context.any")
  public func armWriteKernelTranslationRootRegister(_ value: UInt64) { writeTTBR1(value) }

  /// Map the enable trampoline into `transition` at the physical addresses
  /// it is loaded at. Call with the MMU off, where the trampoline's own
  /// addresses are physical.
  @_semantics("tarwin.context.any")
  public func armMapEnableTrampoline(into transition: inout ArmTransitionTranslation) -> Bool {
    var page = enableTranslationStart() & ~UInt64(16383)
    let end = enableTranslationEnd()
    while page < end {
      guard transition.insertIdentityCode(physical: page) else { return false }
      page += 16384
    }
    return true
  }

  /// Turn stage-one translation on and continue at `continuation` (an
  /// upper-half function address) on `stackTop` (an upper-half, 16-byte
  /// aligned stack pointer) with `argument` as its only parameter. Tarwin
  /// §6.6 hands the kernel the CPU at EL2 with the MMU off; this is the one
  /// place that changes it (decision AA-044).
  ///
  /// Before the call: interrupts are masked, HCR_EL2 holds
  /// `armEL2VHEHypervisorControl`, TCR2 and the permission-indirection
  /// registers hold `configuration`'s values when it has them, `transition`
  /// received `armMapEnableTrampoline`, and `kernel` maps the continuation,
  /// its stack and everything it touches. `systemControl` is the complete
  /// SCTLR_EL2 value and must set M.
  ///
  /// It returns only on refusal, with the MMU still off and no register
  /// changed. On success the caller's physical-address stack is abandoned.
  @_semantics("tarwin.context.any")
  public func armEnableTranslation(
    transition: borrowing ArmFinishedTransitionRoot, kernel: borrowing ArmFinishedKernelRoot,
    configuration: ArmEL2TranslationConfiguration, systemControl: UInt64,
    continuation: UInt64, stackTop: UInt64, argument: UInt64
  ) -> Bool {
    // One regime has one descriptor format: tables of the other format would
    // be walked with bits [9:8] read as something they are not.
    guard transition.format == configuration.format, kernel.format == configuration.format
    else { return false }
    return enableTranslation(
      transition.physical, kernel.physical, configuration.translationControl,
      configuration.memoryAttributes, systemControl, continuation, stackTop, argument) == 1
  }

  /// Replace the transition root with `lowerRoot` (the physical address of a
  /// lower-half root, for instance an empty one) and invalidate every
  /// translation on every CPU, so nothing of the identity map stays usable.
  /// It refuses unless the caller already runs, with its stack and vectors,
  /// in the upper half and `kernelRoot` is the live upper-half root.
  @_semantics("tarwin.context.any")
  public func armRetireTransitionRoot(lowerRoot: UInt64, kernelRoot: UInt64) -> Bool {
    retireTransitionRoot(lowerRoot, kernelRoot) == 1
  }

  /// TCR2, permission-indirection and permission-overlay registers exist only
  /// with the matching machine-wide feature evidence decoded into
  /// ArmOptionalProcessorFeatures.
  @_semantics("tarwin.context.any")
  public func armReadEL2TranslationControl2() -> UInt64 { readTCR2() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2TranslationControl2(_ value: UInt64) { writeTCR2(value) }
  @_semantics("tarwin.context.any")
  public func armReadEL2PermissionIndirection() -> UInt64 { readPIR() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2PermissionIndirection(_ value: UInt64) { writePIR(value) }
  @_semantics("tarwin.context.any")
  public func armReadEL0PermissionIndirection() -> UInt64 { readPIRE0() }
  @_semantics("tarwin.context.any")
  public func armWriteEL0PermissionIndirection(_ value: UInt64) { writePIRE0(value) }
  @_semantics("tarwin.context.any")
  public func armReadEL2PermissionOverlay() -> UInt64 { readPOR() }
  @_semantics("tarwin.context.any")
  public func armWriteEL2PermissionOverlay(_ value: UInt64) { writePOR(value) }
  @_semantics("tarwin.context.any")
  public func armSetPrivilegedAccessNever() { setPAN() }

  /// Raw EL2 guarded-control-stack control access. These entry points are
  /// valid only after FEAT_GCS has been proven machine-wide. GCSCR policy is
  /// constructed by the security composition; GCSPR normally belongs to the
  /// machine-context switch, with direct access reserved for bootstrap, panic
  /// capture and debug-stop paths that already own the CPU.
  @_semantics("tarwin.context.any")
  public func armReadGCSControl() -> UInt64 { readGCSCR() }
  @_semantics("tarwin.context.any")
  public func armWriteGCSControl(_ value: UInt64) { writeGCSCR(value) }

  /// Raw EL0 guarded-control-stack control access. These entry points are
  /// valid only after FEAT_GCS has been proven machine-wide; the production
  /// publication boundary writes exactly `ArmInitialControlStack.control`.
  @_semantics("tarwin.context.any")
  public func armReadUserGCSControl() -> UInt64 { readGCSCRE0() }
  @_semantics("tarwin.context.any")
  public func armWriteUserGCSControl(_ value: UInt64) { writeGCSCRE0(value) }
  @_semantics("tarwin.context.any")
  public func armReadGCSPointer() -> UInt64 { readGCSPR() }
  @_semantics("tarwin.context.any")
  public func armWriteGCSPointer(_ value: UInt64) { writeGCSPR(value) }

  /// Architected GCS synchronization barrier. Use before reading GCS memory
  /// through a non-GCS access or consuming completion of a GCS operation in a
  /// panic/debug path; ordinary context switching does not open such a window.
  @_semantics("tarwin.context.any")
  public func armGCSSynchronize() { gcsbDSync() }

  /// Execute one validated stage-one broadcast invalidation.  Operand
  /// construction remains exact; this primitive adds the required leading and
  /// trailing barriers in assembly and reports an unknown operation as false.
  @_semantics("tarwin.context.any")
  public func armInvalidateStage1(
    _ operation: ArmTlbiOp, va: UInt64, asid: UInt16, asidBits: UInt8,
    format: ArmDescriptorFormat = .bits48
  ) -> Bool {
    guard let operand = armTlbiOperandForASIDWidth(
      operation, va: va, asid: asid, asidBits: asidBits, format: format)
    else { return false }
    return tlbi(UInt64(operation.rawValue), operand) == 1
  }

  /// Execute one validated FEAT_TLBIRANGE broadcast invalidation. The caller
  /// must already have proved the feature machine-wide; on a CPU without it
  /// the instruction is undefined, so this entry point deliberately does not
  /// probe or fall back. The assembly supplies the same leading and trailing
  /// barriers as the single-page primitive.
  @_semantics("tarwin.context.any")
  public func armInvalidateStage1Range(
    _ operation: ArmTlbiRangeOp, va: UInt64, asid: UInt16, asidBits: UInt8,
    scale: UInt8, num: UInt8, format: ArmDescriptorFormat = .bits48
  ) -> Bool {
    guard let operand = armTlbiRangeOperand(
      operation, va: va, asid: asid, asidBits: asidBits, scale: scale, num: num,
      format: format)
    else { return false }
    return tlbi(UInt64(operation.rawValue), operand) == 1
  }

  /// Execute every remaining step of a fixed-storage invalidation plan on
  /// this CPU. Each assembly primitive carries the required barrier pair, so
  /// every completed instruction is individually synchronized; a false return
  /// means an implementation rejected an operation after any earlier steps had
  /// already become globally visible. The unexecuted step remains at the front of
  /// the plan, so a caller can diagnose or retry it; earlier invalidation cannot
  /// be rolled back, but over-invalidation never violates memory correctness. Cross-core shootdown
  /// membership and page-table-write ordering remain composition invariants.
  @_semantics("tarwin.context.any")
  public func armInvalidateStage1Plan(_ plan: inout ArmTlbiInvalidationPlan) -> Bool {
    while !plan.isFinished {
      let beforeStep = plan
      guard let step = plan.nextStep() else { return false }
      let completed: Bool
      switch step {
      case let .single(operation, _, operand):
        completed = tlbi(UInt64(operation.rawValue), operand) == 1
      case let .range(operation, _, _, _, _, operand):
        completed = tlbi(UInt64(operation.rawValue), operand) == 1
      }
      guard completed else {
        plan = beforeStep
        return false
      }
    }
    return plan.isFinished
  }

  @_semantics("tarwin.context.any")
  public func armWaitForInterrupt() { waitForInterrupt() }
  @_semantics("tarwin.context.any")
  public func armSendEvent() { sendEvent() }
  @_semantics("tarwin.context.any")
  public func armSpinPause() { pause() }

  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_read_iar1") private func iccReadIAR1() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_eoir1") private func iccWriteEOIR1(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_dir") private func iccWriteDIR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_read_pmr") private func iccReadPMR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_pmr") private func iccWritePMR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_bpr1") private func iccWriteBPR1(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_igrpen1") private func iccWriteIGRPEN1(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_read_igrpen1") private func iccReadIGRPEN1() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_sgi1r") private func iccWriteSGI1R(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_read_sre_el2") private func iccReadSRE() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_sre_el2") private func iccWriteSRE(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_read_ctlr_el1") private func iccReadCTLR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_icc_write_ctlr_el1") private func iccWriteCTLR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_gic_cpu_init") private func gicCPUInit(_ interruptsOnPMR: UInt64) -> UInt64

  /// KernelInterruptMask implementation for ordinary interrupts delivered
  /// through the machine's mandatory GICv3 CPU interface. It uses ICC_PMR
  /// rather than DAIF so watchdog and profiling priorities in Tarwin's
  /// pseudo-NMI band remain signalable inside short ordinary-interrupt
  /// critical sections. The token is the complete prior PMR byte; a nested
  /// mask never weakens an already stronger priority mask.
  public struct ArmGICOrdinaryInterruptMask: KernelInterruptMask {
    public let policy: ArmGICPseudoNMIPolicy

    @_semantics("tarwin.context.any")
    public init(policy: ArmGICPseudoNMIPolicy) {
      self.policy = policy
    }

    @_semantics("tarwin.context.any")
    public func maskInterrupts() -> UInt64 {
      let token = ArmGICCPUInterface.readPriorityMask()
      let masked = policy.priorityMaskMaskingOrdinaryInterrupts(
        currentPMR: UInt8(token & 0xff))
      ArmGICCPUInterface.writePriorityMask(UInt64(masked))
      return token
    }

    @_semantics("tarwin.context.any")
    public func restoreInterrupts(_ token: UInt64) {
      ArmGICCPUInterface.writePriorityMask(token)
    }
  }

  /// Local GICv3 CPU-interface access.  Redistributor wake, LPI tables, ITS
  /// translation, routing and interrupt-object serialization are composition
  /// responsibilities; these operations mutate only this CPU's interface.
  public enum ArmGICCPUInterface {
    @_semantics("tarwin.context.any")
    public static func acknowledgeGroup1() -> UInt64 { iccReadIAR1() }
    @_semantics("tarwin.context.any")
    public static func endGroup1(_ interrupt: UInt64) { iccWriteEOIR1(interrupt) }
    @_semantics("tarwin.context.any")
    public static func deactivate(_ interrupt: UInt64) { iccWriteDIR(interrupt) }
    @_semantics("tarwin.context.any")
    public static func readPriorityMask() -> UInt64 { iccReadPMR() }
    @_semantics("tarwin.context.any")
    public static func writePriorityMask(_ value: UInt64) { iccWritePMR(value) }
    @_semantics("tarwin.context.any")
    public static func writeGroup1BinaryPoint(_ value: UInt64) { iccWriteBPR1(value) }
    @_semantics("tarwin.context.any")
    public static func writeGroup1Enable(_ value: UInt64) { iccWriteIGRPEN1(value) }
    @_semantics("tarwin.context.any")
    public static func readGroup1Enable() -> UInt64 { iccReadIGRPEN1() }
    @_semantics("tarwin.context.any")
    public static func sendGroup1SGI(_ value: UInt64) { iccWriteSGI1R(value) }
    @_semantics("tarwin.context.any")
    public static func readSystemRegisterEnable() -> UInt64 { iccReadSRE() }
    @_semantics("tarwin.context.any")
    public static func writeSystemRegisterEnable(_ value: UInt64) { iccWriteSRE(value) }
    @_semantics("tarwin.context.any")
    public static func readControl() -> UInt64 { iccReadCTLR() }
    @_semantics("tarwin.context.any")
    public static func writeControl(_ value: UInt64) { iccWriteCTLR(value) }

    /// Initialize this CPU interface for Tarwin's Group-1 interrupt delivery.
    /// The assembly primitive enables and read-back-proves the system-register
    /// interface, selects separate EOIR/DIR deactivation, clears inherited
    /// active-priority state for exactly the implemented priority width,
    /// programs a zero binary point and publishes the policy's interrupts-on
    /// PMR before enabling Group 1. A false result is unsupported-hardware or
    /// firmware-control evidence and must stop interrupt publication on this
    /// CPU; it is never a partially usable controller.
    @_semantics("tarwin.context.any")
    public static func initializeForTarwin(policy: ArmGICPseudoNMIPolicy) -> Bool {
      gicCPUInit(UInt64(policy.interruptsOnPMR)) == 1
    }

    /// Publish Tarwin's pseudo-NMI priority gate: watchdog and profiling
    /// remain signalable, ordinary priorities are masked.
    @_semantics("tarwin.context.any")
    public static func maskOrdinaryInterrupts(_ policy: ArmGICPseudoNMIPolicy) {
      iccWritePMR(UInt64(policy.maskOrdinaryInterruptsPMR))
    }

    /// Return the priority mask to the policy's interrupts-on value.
    @_semantics("tarwin.context.any")
    public static func unmaskInterrupts(_ policy: ArmGICPseudoNMIPolicy) {
      iccWritePMR(UInt64(policy.interruptsOnPMR))
    }
  }
#endif
