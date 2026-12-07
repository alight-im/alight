/// Byte offsets in the x64 exception frame saved by the privileged vector
/// entry.  The frame base is 64-byte aligned so the fixed 1 KiB ordinary-state
/// XSAVE area at offset 256 satisfies the architectural alignment rule.
public enum X64TrapLayout {
  public static let rax = 0, rbx = 8, rcx = 16, rdx = 24
  public static let rsi = 32, rdi = 40, rbp = 48, rsp = 56
  public static let r8 = 64, r9 = 72, r10 = 80, r11 = 88
  public static let r12 = 96, r13 = 104, r14 = 112, r15 = 120
  public static let rip = 128, rflags = 136, cs = 144, ss = 152
  public static let error = 160, vector = 168, cr2 = 176, fromUser = 184
  public static let fred = 192, fredEventInfo = 200, fredEventData = 208
  public static let fredCS = 216
  /// IA32_U_CET and IA32_PL3_SSP captured from a ring-3 entry and restored
  /// before that thread returns to ring three. IA32_XFD_ERR is the exact
  /// first-use vector evidence of a user #NM; entry copies it here and clears
  /// the per-CPU MSR before dispatch so a later trap cannot overwrite it.
  /// These occupy otherwise reserved words before the aligned XSAVE image,
  /// so the frame allocation and alignment contract are unchanged.
  public static let userCET = 224, userSSP = 232, xfdError = 240
  public static let xsave = 256
  public static let xsaveBytes = 1024
  public static let iretTail = 1280
  public static let allocationSize = 1408
  public static let alignment = 64

  /// Architectural x64 syscall vector used inside the trap-frame interface;
  /// it is outside the hardware IDT range and therefore unambiguous.
  public static let syscallVector: UInt64 = 256
}

/// Bounded view of the architectural state saved by x64 exception, interrupt
/// or syscall entry.  The backing frame is pinned kernel memory owned by the
/// interrupted thread or stop path; callers hold that ownership for the view's
/// whole use.  Synchronous dispatch may update only the four published syscall
/// result registers (rax, rdx, rsi, rdi); every other byte of interrupted
/// state is immutable here unless a deliberate repair path reconstructs it.
@safe
public struct X64TrapFrame: ~Copyable {
  private let bytes: UnsafeMutableRawBufferPointer

  // Invariant: Stores the buffer after checking it holds a whole 64-byte-
  // aligned trap allocation; nothing is read. The caller of this `@unsafe`
  // initializer vouches that the frame is pinned and exclusively held for
  // this view's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(bytes: UnsafeMutableRawBufferPointer) {
    guard bytes.count >= X64TrapLayout.allocationSize, let base = bytes.baseAddress,
      UInt(bitPattern: base) & UInt(X64TrapLayout.alignment - 1) == 0
    else { return nil }
    unsafe self.bytes = unsafe bytes
  }

  // Invariant: Only this type's accessors call this, with `X64TrapLayout`
  // offsets below `X64TrapLayout.allocationSize`, which the initializer
  // checked against `bytes.count` together with a non-nil, 64-byte-aligned
  // base.
  @_semantics("tarwin.context.any")
  private func loadWord(_ offset: Int) -> UInt64 {
    unsafe bytes.baseAddress!.load(fromByteOffset: offset, as: UInt64.self)
  }

  // Invariant: Only the validated frame-mutation methods call this, with
  // `X64TrapLayout` offsets below `X64TrapLayout.allocationSize`, which the
  // initializer checked against `bytes.count` together with a non-nil,
  // 64-byte-aligned base.
  @_semantics("tarwin.context.any")
  private func storeWord(_ offset: Int, _ value: UInt64) {
    unsafe bytes.baseAddress!.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }

  /// Read one interrupted general register in frame order.  Index seven is
  /// the interrupted stack pointer metadata, not a live kernel stack pointer.
  @_semantics("tarwin.context.any")
  public func integerRegister(_ index: Int) -> UInt64? {
    guard index >= 0, index < 16 else { return nil }
    return loadWord(index * 8)
  }

  @_semantics("tarwin.context.any")
  public var instructionPointer: UInt64 { loadWord(X64TrapLayout.rip) }
  @_semantics("tarwin.context.any")
  public var flags: UInt64 { loadWord(X64TrapLayout.rflags) }
  @_semantics("tarwin.context.any")
  public var codeSegment: UInt64 { loadWord(X64TrapLayout.cs) }
  @_semantics("tarwin.context.any")
  public var stackSegment: UInt64 { loadWord(X64TrapLayout.ss) }
  @_semantics("tarwin.context.any")
  public var errorCode: UInt64 { loadWord(X64TrapLayout.error) }
  @_semantics("tarwin.context.any")
  public var vector: UInt64 { loadWord(X64TrapLayout.vector) }
  @_semantics("tarwin.context.any")
  public var exceptionVector: X64ExceptionVector? {
    vector <= 31 ? X64ExceptionVector(rawValue: UInt8(vector)) : nil
  }
  @_semantics("tarwin.context.any")
  public var pageFaultError: X64PageFaultError? {
    exceptionVector == .pageFault ? X64PageFaultError(rawValue: errorCode) : nil
  }
  @_semantics("tarwin.context.any")
  public var controlProtectionError: X64ControlProtectionError? {
    exceptionVector == .controlProtection ? X64ControlProtectionError(rawValue: errorCode) : nil
  }
  @_semantics("tarwin.context.any")
  public var faultAddress: UInt64 { loadWord(X64TrapLayout.cr2) }
  @_semantics("tarwin.context.any")
  public var isUserException: Bool { loadWord(X64TrapLayout.fromUser) == 1 }
  @_semantics("tarwin.context.any")
  public var isSyscall: Bool { vector == X64TrapLayout.syscallVector }

  /// Whether entry arrived through FRED rather than legacy IDT/SYSCALL
  /// delivery. When true, the two following properties are the complete
  /// architectural evidence needed for the matching ERETU/ERETS transition.
  @_semantics("tarwin.context.any")
  public var usesFRED: Bool { loadWord(X64TrapLayout.fred) == 1 }

  /// The complete SS/event-information word exactly as FRED delivered it,
  /// fail-closed through the architectural decoder. Its low sixteen bits are
  /// also the interrupted SS selector exposed by `stackSegment`.
  @_semantics("tarwin.context.any")
  public var fredEventInfo: X64FREDEventInfo? {
    guard usesFRED else { return nil }
    return X64FREDEventInfo(rawValue: loadWord(X64TrapLayout.fredEventInfo))
  }

  /// FRED event data, such as the page-fault address or debug status the
  /// architecture binds to the event, preserved independently of later
  /// control/debug-register mutation.
  @_semantics("tarwin.context.any")
  public var fredEventData: UInt64? {
    usesFRED ? loadWord(X64TrapLayout.fredEventData) : nil
  }

  /// The complete CS word FRED delivered, including the interrupted stack
  /// level and wait-for-endbranch state. `codeSegment` remains the selector.
  @_semantics("tarwin.context.any")
  public var fredCS: X64FREDCS? {
    guard usesFRED else { return nil }
    return X64FREDCS(rawValue: loadWord(X64TrapLayout.fredCS))
  }

  /// The IA32_U_CET control word captured at this user entry, or nil for a
  /// kernel entry. On a machine where CR4.CET was active the assembly captured
  /// it before dispatch, making it thread state across sleeps and CPU migration.
  @_semantics("tarwin.context.any")
  public var userControlFlow: UInt64? {
    isUserException ? loadWord(X64TrapLayout.userCET) : nil
  }

  /// The IA32_PL3_SSP user shadow-stack pointer captured at this user entry,
  /// or nil for a kernel entry. The value is architectural thread state, not
  /// proof that its address is currently mapped or owned by the thread.
  @_semantics("tarwin.context.any")
  public var userShadowStackPointer: UInt64? {
    isUserException ? loadWord(X64TrapLayout.userSSP) : nil
  }

  /// Whether the two captured control-flow words have the architectural and
  /// Tarwin policy shape required for a ring-3 return. Memory ownership and
  /// the shadow-stack page encoding remain composition obligations.
  @_semantics("tarwin.context.any")
  public func validUserControlFlow(la57: Bool) -> Bool {
    guard let control = userControlFlow, let pointer = userShadowStackPointer else { return false }
    return x64ValidUserControlFlowState(control: control, shadowStackPointer: pointer, la57: la57)
  }

  /// The IA32_XFD_ERR evidence captured for a user device-not-available
  /// trap, or nil for every other frame. Entry zeroes the architectural MSR
  /// after copying it, so this word—not a second MSR read by composition—is
  /// the complete evidence for the lazy extended-vector admission decision.
  @_semantics("tarwin.context.any")
  public var extendedFeatureDisableError: UInt64? {
    guard isUserException, exceptionVector == .deviceNotAvailable else { return nil }
    return loadWord(X64TrapLayout.xfdError)
  }

  /// Classify this exact frame with the architecture dispatcher. XFD evidence
  /// comes from the frame because the entry assembly has already consumed the
  /// per-CPU architectural MSR.
  @_semantics("tarwin.context.any")
  public func disposition(
    copyFaults: X64ExpectedUserCopyFaults,
    probeRecovery: X64ProbeTrapRecovery? = nil
  ) -> X64ExceptionDisposition {
    x64ExceptionDisposition(
      vector: vector, errorCode: errorCode, instructionPointer: instructionPointer,
      fromUser: isUserException, xfdError: extendedFeatureDisableError ?? 0,
      probeRecovery: probeRecovery, copyFaults: copyFaults)
  }

  /// Replace the stopped user frame's control-flow state. This is deliberately
  /// narrower than a raw frame write: reserved bits and the architectural
  /// WRSS/legacy-interworking/NOTRACK bypasses are refused, as are null,
  /// misaligned, kernel-half and noncanonical shadow-stack pointers.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setUserControlFlow(
    control: UInt64, shadowStackPointer: UInt64, la57: Bool
  ) -> Bool {
    guard isUserException,
      x64ValidUserControlFlowState(
        control: control, shadowStackPointer: shadowStackPointer, la57: la57)
    else { return false }
    storeWord(X64TrapLayout.userCET, control)
    storeWord(X64TrapLayout.userSSP, shadowStackPointer)
    return true
  }

  /// Update the four syscall result registers exactly as §10.2 requires:
  /// rax status, rdx detail, rsi and rdi values.  No other frame mutation is
  /// offered by the system-call interface itself; the kernel debugger's
  /// explicit stopped-frame writes are below.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setCallResults(status: UInt64, detail: UInt64, value0: UInt64, value1: UInt64) -> Bool {
    guard isSyscall else { return false }
    storeWord(X64TrapLayout.rax, status)
    storeWord(X64TrapLayout.rdx, detail)
    storeWord(X64TrapLayout.rsi, value0)
    storeWord(X64TrapLayout.rdi, value1)
    return true
  }

  /// RFLAGS bits a debugger may change in a stopped frame: the arithmetic
  /// condition bits, trap flag, interrupt-enable, direction and resume flag.
  /// IOPL, nested-task, virtual-8086 and the processor's feature/reporting
  /// bits are part of the frame's protection shape and must remain exactly as
  /// the exception saved them.
  @_semantics("tarwin.context.any")
  private static var debuggerWritableFlags: UInt64 {
    (1 << 0) | (1 << 2) | (1 << 4) | (1 << 6) | (1 << 7) | (1 << 8)
      | (1 << 9) | (1 << 10) | (1 << 11) | (1 << 16)
  }

  /// Write one stopped general register for the kernel debugger. Index seven
  /// is the interrupted stack pointer and receives the same canonical-half
  /// validation as `setDebuggerStackPointer`.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerRegister(_ index: Int, _ value: UInt64, la57: Bool) -> Bool {
    guard index >= 0, index < 16 else { return false }
    if index == 7 { return setDebuggerStackPointer(value, la57: la57) }
    storeWord(index * 8, value)
    return true
  }

  /// Set the stopped frame's interrupted stack pointer. A user frame may
  /// resume only in the canonical low user half and a kernel frame only in
  /// the canonical kernel half; x86 does not impose a universal stack
  /// alignment at an arbitrary interrupted instruction.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerStackPointer(_ value: UInt64, la57: Bool) -> Bool {
    let valid = isUserException
      ? x64CanonicalUserAddress(value, la57: la57)
      : x64CanonicalKernelAddress(value, la57: la57)
    guard valid else { return false }
    storeWord(X64TrapLayout.rsp, value)
    return true
  }

  /// Set the stopped frame's interrupted program counter. x64 instructions
  /// have no uniform alignment, but the resume address must be canonical for
  /// the privilege level the frame will return to.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerProgramCounter(_ value: UInt64, la57: Bool) -> Bool {
    let valid = isUserException
      ? x64CanonicalUserAddress(value, la57: la57)
      : x64CanonicalKernelAddress(value, la57: la57)
    guard valid else { return false }
    storeWord(X64TrapLayout.rip, value)
    return true
  }

  /// Redirect a kernel-mode trap to a kernel recovery landing pad with its
  /// first architecture argument in RDI. This is the x64 frame operation a
  /// native-probe trap performs after `ProbeTrapResume` has proved ownership:
  /// the interrupted stack pointer, interrupt-enable state, error evidence
  /// and every other general register are preserved exactly, while RIP and
  /// the first argument register are replaced in one validated repair.
  ///
  /// The target must be canonical kernel text. Whether it is the probe
  /// package's landing pad, and whether that pad begins with ENDBR64 where
  /// indirect-branch tracking is active, are composition proofs rather than
  /// facts this frame can inspect. A FRED frame's wait-for-ENDBRANCH
  /// auxiliary bit is cleared because the original interrupted control-flow
  /// expectation belongs to the trapping instruction stream, not to the
  /// recovery landing pad. Legacy interrupt delivery has no such frame word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func resumeKernelTrap(
    programCounter: UInt64, argument: UInt64, la57: Bool = false
  ) -> Bool {
    guard let recovery = X64ProbeTrapRecovery(
      programCounter: programCounter, argument: argument, la57: la57)
    else { return false }
    return resumeKernelTrap(recovery)
  }

  /// Apply dispatcher-proved native-probe recovery to this kernel trap frame.
  /// The recovery value already proved its landing pad canonical for the
  /// machine's paging mode when it was constructed; this operation still
  /// proves the frame's kernel origin and then performs exactly the PR-045
  /// mutation.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func resumeKernelTrap(_ recovery: X64ProbeTrapRecovery) -> Bool {
    guard !isUserException else { return false }
    storeWord(X64TrapLayout.rip, recovery.programCounter)
    storeWord(X64TrapLayout.rdi, recovery.argument)
    if usesFRED {
      storeWord(X64TrapLayout.fredCS, loadWord(X64TrapLayout.fredCS) & ~(UInt64(1) << 18))
    }
    return true
  }

  /// Write debugger-controlled RFLAGS bits while preserving every protection
  /// and processor-state bit the exception saved. Bit one must remain the
  /// architectural one. This is where a debug image arms or clears TF for a
  /// single-step; x64 has no separate monitor control register for stepping.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerFlags(_ value: UInt64) -> Bool {
    guard value & 2 == 2 else { return false }
    let fixedMask = ~Self.debuggerWritableFlags
    guard value & fixedMask == flags & fixedMask else { return false }
    storeWord(X64TrapLayout.rflags, value)
    return true
  }

  /// The RFLAGS protection shape a resumed user frame must keep exactly.
  /// IOPL (bits 12...13) must be zero: a nonzero IOPL would let ring-three
  /// code execute every port access regardless of the TSS permission bitmap,
  /// bypassing the I/O-port ownership machinery entirely, and would let user
  /// POPF control the interrupt flag. Nested-task (bit 14) and virtual-8086
  /// mode (bit 17) are ring-zero or legacy-real-mode execution states no
  /// long-mode user frame may carry. The arithmetic condition bits, trap,
  /// interrupt-enable, direction, resume and alignment-check flags are
  /// legitimate user state and are not part of this shape.
  @_semantics("tarwin.context.any")
  private static var userFrameProtectionMask: UInt64 {
    (3 << 12) | (1 << 14) | (1 << 17)
  }

  /// Whether a user frame's flags keep Tarwin's exact protection shape:
  /// the architectural fixed-one bit set and every protection bit clear.
  @_semantics("tarwin.context.any")
  public static func x64UserFrameFlagsValid(_ flags: UInt64) -> Bool {
    flags & 2 == 2 && flags & userFrameProtectionMask == 0
  }

  /// Validate only fixed architectural facts required before resuming user
  /// execution.  This proves frame encoding, never process memory, authority,
  /// CET user state or image integrity. The flag protection shape is proved
  /// here because resume is the boundary after which ring three executes:
  /// entry captures flags the hardware itself constrained, but a frame that
  /// was repaired or reconstructed must not carry IOPL, nested-task or
  /// virtual-8086 state back to user mode.
  @_semantics("tarwin.context.any")
  public func canResumeUser(la57: Bool) -> Bool {
    isUserException && codeSegment & 3 == 3 && stackSegment & 3 == 3
      && Self.x64UserFrameFlagsValid(flags)
      && x64CanonicalUserAddress(instructionPointer, la57: la57)
      && x64CanonicalUserAddress(integerRegister(7) ?? 0, la57: la57)
  }
}

/// Whether `address` is canonical in the low user half.  The null guard keeps
/// every Tarwin user mapping at or above 2^32 regardless of paging level.
@_semantics("tarwin.context.any")
public func x64CanonicalUserAddress(_ address: UInt64, la57: Bool) -> Bool {
  address >= UInt64(1) << 32 && address < UInt64(1) << (la57 ? 56 : 47)
}
