#if canImport(TarwinArchAarch64)
  import TarwinArchAarch64
  import TarwinPanic

  /// A kernel fault in the aarch64 port's trap frame (`ArmTrapLayout`).
  ///
  /// Register section: x0 to x30, the interrupted stack pointer, the
  /// exception link (the faulting program counter), the saved program
  /// status, the syndrome and the fault address: 36 words.
  public enum ArmKernelFaultFrame: KernelFaultFrame {
    @_semantics("tarwin.context.any")
    public static var registerWords: Int { 36 }

    @_semantics("tarwin.context.any")
    public static func frameOffset(ofRegisterWord index: Int) -> Int {
      switch index {
      case 31: return ArmTrapLayout.sp
      case 32: return ArmTrapLayout.elr
      case 33: return ArmTrapLayout.spsr
      case 34: return ArmTrapLayout.esr
      case 35: return ArmTrapLayout.faultAddress
      default: return index * 8
      }
    }

    @_semantics("tarwin.context.any")
    public static var programCounterOffset: Int { ArmTrapLayout.elr }
    @_semantics("tarwin.context.any")
    public static var framePointerOffset: Int { 29 * 8 }
    @_semantics("tarwin.context.any")
    public static var frameRecords: FrameRecordLayout { .atFramePointer }

    /// A synchronous tag-check fault on a kernel access is memory corruption
    /// found by tagging (`TARWIN-P0003`); a `brk` at a registered trap site
    /// carries the site's code; anything else is an unexpected kernel fault.
    /// The fault address is reported for the classes that set it (aborts, a
    /// misaligned program counter, a watchpoint) unless the syndrome says it
    /// is not valid.
    @_semantics("tarwin.context.any")
    public static func cause(
      cpu: UInt32, word: (Int) -> UInt64, trapSite: (UInt64) -> UInt16?
    ) -> PanicCause {
      let raw = word(ArmTrapLayout.esr)
      let pc = word(ArmTrapLayout.elr)
      let syndrome = ArmExceptionSyndrome(rawValue: raw)
      let exceptionClass = syndrome.exceptionClass
      if exceptionClass == .breakpointInstruction64, let site = trapSite(pc) {
        return .kernelTrap(cpu: cpu, pc: pc, siteCode: site)
      }
      var address: UInt64 = 0
      if let abort = syndrome.dataAbort {
        if !abort.faultNotValid { address = word(ArmTrapLayout.faultAddress) }
        if abort.faultStatus.isSynchronousTagCheckFault {
          return .tagCheck(cpu: cpu, pc: pc, address: address, syndrome: raw)
        }
      } else if syndrome.isInstructionAbort {
        // FnV, as in a data abort's syndrome.
        if raw & (1 << 10) == 0 { address = word(ArmTrapLayout.faultAddress) }
      } else if exceptionClass == .pcAlignment || exceptionClass == .watchpointCurrent
        || exceptionClass == .watchpointLower
      {
        address = word(ArmTrapLayout.faultAddress)
      }
      return .kernelFault(cpu: cpu, pc: pc, address: address, syndrome: raw)
    }
  }
#endif
