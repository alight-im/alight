#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_daif_mask") private func daifMask() -> UInt64
  @_extern(c, "tarwin_aarch64_daif_read") private func daifRead() -> UInt64
  @_extern(c, "tarwin_aarch64_daif_write") private func daifWrite(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_read_percpu_base") private func readPerCPUBase() -> UInt64
  @_extern(c, "tarwin_aarch64_write_percpu_base") private func writePerCPUBase(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_read_mpidr") private func readMPIDR() -> UInt64
  @_extern(c, "tarwin_aarch64_read_cntfrq") private func readCNTFRQ() -> UInt64
  @_extern(c, "tarwin_aarch64_read_cntvct") private func readCNTVCT() -> UInt64
  @_extern(c, "tarwin_aarch64_read_id_registers") private func readIDRegisters(_ out: UInt64)
  @_extern(c, "tarwin_aarch64_read_hcr") private func readHCR() -> UInt64
  @_extern(c, "tarwin_aarch64_write_hcr") private func writeHCR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_read_cptr") private func readCPTR() -> UInt64
  @_extern(c, "tarwin_aarch64_write_cptr") private func writeCPTR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_read_sctlr") private func readSCTLR() -> UInt64
  @_extern(c, "tarwin_aarch64_write_sctlr") private func writeSCTLR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_write_tcr") private func writeTCR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_write_mair") private func writeMAIR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_set_pan") private func setPAN()
  @_extern(c, "tarwin_aarch64_tlbi") private func tlbi(_ op: UInt64, _ operand: UInt64) -> UInt64
  @_extern(c, "tarwin_aarch64_wfi") private func waitForInterrupt()
  @_extern(c, "tarwin_aarch64_sev") private func sendEvent()
  @_extern(c, "tarwin_aarch64_pause") private func pause()

  /// Mask debug exceptions, SError, IRQ and FIQ, returning the previous DAIF.
  /// The returned token is the only correct restore value for nested masking.
  public func armMaskArchitectedExceptions() -> UInt64 { daifMask() }
  public func armArchitectedExceptionMask() -> UInt64 { daifRead() }

  /// Restore a token returned by `armMaskArchitectedExceptions`.  Callers must
  /// not invent a DAIF value: user-visible interrupt state is in SPSR, not here.
  public func armRestoreArchitectedExceptionMask(_ token: UInt64) { daifWrite(token) }

  /// TPIDR_EL1 is the kernel per-CPU base.  Offset zero publishes the aligned
  /// exception-stack top and offset eight the entry-owned nesting count.
  public func armPerCPUBase() -> UInt64 { readPerCPUBase() }

  /// Install the aligned per-CPU block for this CPU.  The caller owns the block,
  /// keeps it pinned and private, initializes its exception-control words before
  /// vectors are installed, and never aliases user or DMA memory.
  public func armInstallPerCPUBase(_ base: UInt64) -> Bool {
    guard base != 0, base & 15 == 0 else { return false }
    writePerCPUBase(base)
    return readPerCPUBase() == base
  }

  public func armProcessorAffinity() -> UInt64 { readMPIDR() }
  public func armCounterFrequency() -> UInt64 { readCNTFRQ() }
  public func armVirtualCounter() -> UInt64 { readCNTVCT() }

  /// Fill at least seventeen words in the exact order consumed by
  /// `ArmProcessorFeatures`.  The caller owns pinned writable kernel memory;
  /// the primitive performs no allocation and never treats input as a pointer.
  /// Seventeen words are mandatory because feature admission includes the
  /// optional PFR2/ZFR0/SMFR0/MMFR3/MMFR4 evidence as zero when absent.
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
  public func armReadHypervisorControl() -> UInt64 { readHCR() }
  public func armWriteHypervisorControl(_ value: UInt64) { writeHCR(value) }
  public func armReadEL2CoprocessorControl() -> UInt64 { readCPTR() }
  public func armWriteEL2CoprocessorControl(_ value: UInt64) { writeCPTR(value) }
  public func armReadEL2SystemControl() -> UInt64 { readSCTLR() }
  public func armWriteEL2SystemControl(_ value: UInt64) { writeSCTLR(value) }
  public func armWriteEL2TranslationControl(_ value: UInt64) { writeTCR(value) }
  public func armWriteEL2MemoryAttributes(_ value: UInt64) { writeMAIR(value) }
  public func armSetPrivilegedAccessNever() { setPAN() }

  /// Execute one validated stage-one broadcast invalidation.  Operand
  /// construction remains exact; this primitive adds the required leading and
  /// trailing barriers in assembly and reports an unknown operation as false.
  public func armInvalidateStage1(_ operation: ArmTlbiOp, va: UInt64, asid: UInt16) -> Bool {
    guard let operand = armTlbiOperand(operation, va: va, asid: asid) else { return false }
    return tlbi(UInt64(operation.rawValue), operand) == 1
  }

  public func armWaitForInterrupt() { waitForInterrupt() }
  public func armSendEvent() { sendEvent() }
  public func armSpinPause() { pause() }

  @_extern(c, "tarwin_aarch64_icc_read_iar1") private func iccReadIAR1() -> UInt64
  @_extern(c, "tarwin_aarch64_icc_write_eoir1") private func iccWriteEOIR1(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_icc_write_dir") private func iccWriteDIR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_icc_write_pmr") private func iccWritePMR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_icc_write_bpr1") private func iccWriteBPR1(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_icc_write_igrpen1") private func iccWriteIGRPEN1(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_icc_read_igrpen1") private func iccReadIGRPEN1() -> UInt64
  @_extern(c, "tarwin_aarch64_icc_write_sgi1r") private func iccWriteSGI1R(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_icc_read_sre_el2") private func iccReadSRE() -> UInt64
  @_extern(c, "tarwin_aarch64_icc_write_sre_el2") private func iccWriteSRE(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_icc_write_ctlr_el1") private func iccWriteCTLR(_ value: UInt64)

  /// Local GICv3 CPU-interface access.  Redistributor wake, LPI tables, ITS
  /// translation, routing and interrupt-object serialization are composition
  /// responsibilities; these operations mutate only this CPU's interface.
  public enum ArmGICCPUInterface {
    public static func acknowledgeGroup1() -> UInt64 { iccReadIAR1() }
    public static func endGroup1(_ interrupt: UInt64) { iccWriteEOIR1(interrupt) }
    public static func deactivate(_ interrupt: UInt64) { iccWriteDIR(interrupt) }
    public static func writePriorityMask(_ value: UInt64) { iccWritePMR(value) }
    public static func writeGroup1BinaryPoint(_ value: UInt64) { iccWriteBPR1(value) }
    public static func writeGroup1Enable(_ value: UInt64) { iccWriteIGRPEN1(value) }
    public static func readGroup1Enable() -> UInt64 { iccReadIGRPEN1() }
    public static func sendGroup1SGI(_ value: UInt64) { iccWriteSGI1R(value) }
    public static func readSystemRegisterEnable() -> UInt64 { iccReadSRE() }
    public static func writeSystemRegisterEnable(_ value: UInt64) { iccWriteSRE(value) }
    public static func writeControl(_ value: UInt64) { iccWriteCTLR(value) }
  }
#endif
