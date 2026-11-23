#if canImport(TarwinArchRv64)
  import TarwinArchRv64
  import TarwinPanic

  /// A kernel fault in the rv64 port's trap frame (`Rv64TrapLayout`).
  ///
  /// Register section: x1 to x31 in architecture order, then sepc, sstatus,
  /// scause and stval: 35 words.
  public enum Rv64KernelFaultFrame: KernelFaultFrame {
    @_semantics("tarwin.context.any")
    public static var registerWords: Int { 35 }
    @_semantics("tarwin.context.any")
    public static func frameOffset(ofRegisterWord index: Int) -> Int { index * 8 }
    @_semantics("tarwin.context.any")
    public static var programCounterOffset: Int { Rv64TrapLayout.sepc }
    @_semantics("tarwin.context.any")
    public static var framePointerOffset: Int { Rv64TrapLayout.s0 }
    @_semantics("tarwin.context.any")
    public static var frameRecords: FrameRecordLayout { .belowFramePointer }

    /// The syndrome is scause. stval is an address for page faults, access
    /// faults and misaligned addresses; for the other causes it is not one
    /// (an instruction's bits, a software check's kind) and stays in the
    /// register section only. A trap instruction at a registered trap site
    /// carries the site's code: `unimp`, which the compiler emits and which
    /// raises an illegal instruction, or `ebreak`.
    @_semantics("tarwin.context.any")
    public static func cause(
      cpu: UInt32, word: (Int) -> UInt64, trapSite: (UInt64) -> UInt16?
    ) -> PanicCause {
      let cause = RvTrapCause(rawValue: word(Rv64TrapLayout.scause))
      let pc = word(Rv64TrapLayout.sepc)
      if cause == .breakpoint || cause == .illegalInstruction, let site = trapSite(pc) {
        return .kernelTrap(cpu: cpu, pc: pc, siteCode: site)
      }
      let misaligned =
        cause == .instructionAddressMisaligned || cause == .loadAddressMisaligned
        || cause == .storeAddressMisaligned
      let address =
        cause.isPageFault || cause.isAccessFault || misaligned ? word(Rv64TrapLayout.stval) : 0
      return .kernelFault(cpu: cpu, pc: pc, address: address, syndrome: cause.rawValue)
    }
  }
#endif
