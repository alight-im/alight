#if canImport(TarwinArchX64)
  import TarwinArchX64
  import TarwinPanic

  /// A kernel fault in the x64 port's trap frame (`X64TrapLayout`).
  ///
  /// Register section: the sixteen general registers in the frame's order
  /// (rax, rbx, rcx, rdx, rsi, rdi, rbp, rsp, r8 to r15), then rip, rflags,
  /// cs, ss, the error code, the vector and CR2: 23 words.
  public enum X64KernelFaultFrame: KernelFaultFrame {
    @_semantics("tarwin.context.any")
    public static var registerWords: Int { 23 }
    @_semantics("tarwin.context.any")
    public static func frameOffset(ofRegisterWord index: Int) -> Int { index * 8 }
    @_semantics("tarwin.context.any")
    public static var programCounterOffset: Int { X64TrapLayout.rip }
    @_semantics("tarwin.context.any")
    public static var framePointerOffset: Int { X64TrapLayout.rbp }
    @_semantics("tarwin.context.any")
    public static var frameRecords: FrameRecordLayout { .atFramePointer }

    /// The syndrome is the vector in the high half and the error code in the
    /// low half. Only a page fault has an address (CR2). A trap
    /// instruction at a registered trap site carries the site's code: `ud2`,
    /// which the compiler emits and which raises an invalid opcode, or
    /// `int3`.
    @_semantics("tarwin.context.any")
    public static func cause(
      cpu: UInt32, word: (Int) -> UInt64, trapSite: (UInt64) -> UInt16?
    ) -> PanicCause {
      let vector = word(X64TrapLayout.vector)
      let pc = word(X64TrapLayout.rip)
      if vector == UInt64(X64ExceptionVector.invalidOpcode.rawValue)
        || vector == UInt64(X64ExceptionVector.breakpoint.rawValue), let site = trapSite(pc) {
        return .kernelTrap(cpu: cpu, pc: pc, siteCode: site)
      }
      let address =
        vector == UInt64(X64ExceptionVector.pageFault.rawValue) ? word(X64TrapLayout.cr2) : 0
      return .kernelFault(
        cpu: cpu, pc: pc, address: address,
        syndrome: vector << 32 | word(X64TrapLayout.error) & 0xffff_ffff)
    }
  }
#endif
