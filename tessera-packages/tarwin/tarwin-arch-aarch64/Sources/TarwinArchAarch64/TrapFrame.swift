/// Bounded view of the architectural state saved by the aarch64 vector entry.
/// The backing frame is pinned kernel memory owned by the interrupted thread
/// or stop path; callers must hold that ownership for the view's whole use.
///
/// Synchronous dispatch may update only x0...x3 as call results. The rest of
/// the interrupted state is immutable to dispatch so it cannot accidentally
/// resume user execution with registers it did not deliberately reconstruct.
/// The separately named debugger writes are for a kernel debugger that has
/// stopped the frame (section 28.5); they keep the frame resumable.
@safe
public struct ArmTrapFrame: ~Copyable {
  private let bytes: UnsafeMutableRawBufferPointer

  // Invariant: Stores the buffer after checking it holds a whole 16-byte-
  // aligned trap frame; nothing is read. The caller of this `@unsafe`
  // initializer vouches that the frame is pinned and exclusively held for this
  // view's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(bytes: UnsafeMutableRawBufferPointer) {
    guard bytes.count >= ArmTrapLayout.size, let base = bytes.baseAddress,
      UInt(bitPattern: base) & 15 == 0
    else { return nil }
    unsafe self.bytes = unsafe bytes
  }

  // Invariant: Only this type's accessors call this, with `ArmTrapLayout`
  // offsets below `ArmTrapLayout.size`, which the initializer checked against
  // `bytes.count` together with a non-nil, 16-byte-aligned base; `faultAddress`
  // checks the larger allocation size before reading past it.
  @_semantics("tarwin.context.any")
  private func loadWord(_ offset: Int) -> UInt64 {
    unsafe bytes.baseAddress!.load(fromByteOffset: offset, as: UInt64.self)
  }

  // Invariant: Only this type's accessors call this, with `ArmTrapLayout`
  // offsets below `ArmTrapLayout.size`, which the initializer checked against
  // `bytes.count` together with a non-nil, 16-byte-aligned base.
  @_semantics("tarwin.context.any")
  private func storeWord(_ offset: Int, _ value: UInt64) {
    unsafe bytes.baseAddress!.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }

  /// Read interrupted x0...x30.
  @_semantics("tarwin.context.any")
  public func integerRegister(_ index: Int) -> UInt64? {
    guard index >= 0, index < 31 else { return nil }
    return loadWord(index * 8)
  }

  /// Update one syscall result register. The architecture entry contract
  /// permits x0...x3 alone to change during synchronous dispatch.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setResultRegister(_ index: Int, _ value: UInt64) -> Bool {
    guard index >= 0, index < 4 else { return false }
    storeWord(index * 8, value)
    return true
  }

  @_semantics("tarwin.context.any")
  public var stackPointer: UInt64 { loadWord(ArmTrapLayout.sp) }
  @_semantics("tarwin.context.any")
  public var exceptionLink: UInt64 { loadWord(ArmTrapLayout.elr) }
  @_semantics("tarwin.context.any")
  public var savedProgramState: UInt64 { loadWord(ArmTrapLayout.spsr) }
  @_semantics("tarwin.context.any")
  public var exceptionSyndrome: ArmExceptionSyndrome {
    ArmExceptionSyndrome(rawValue: loadWord(ArmTrapLayout.esr))
  }

  /// FAR_EL2 captured at entry. It is present only when this view covers the
  /// assembly's complete 864-byte trap allocation; a caller that deliberately
  /// passes just the 848-byte architectural state cannot prove the metadata
  /// word is in bounds, so absence is explicit rather than a zero invention.
  // Invariant: Reads only the buffer's count before `loadWord`, whose offset is
  // then inside the checked allocation size.
  @_semantics("tarwin.context.any")
  public var faultAddress: UInt64? {
    unsafe bytes.count >= ArmTrapLayout.allocationSize ? loadWord(ArmTrapLayout.faultAddress) : nil
  }

  @_semantics("tarwin.context.any")
  public var userThreadPointer: UInt64 { loadWord(ArmTrapLayout.tpidr) }
  @_semantics("tarwin.context.any")
  public var floatingPointControl: UInt64 { loadWord(ArmTrapLayout.fpcr) }
  @_semantics("tarwin.context.any")
  public var floatingPointStatus: UInt64 { loadWord(ArmTrapLayout.fpsr) }

  /// The interrupted user thread's GCSPR_EL0 when FEAT_GCS is active, zero
  /// when the machine-wide feature gate is absent. The entry assembly owns the
  /// hardware feature distinction; consumers must not treat zero as a valid
  /// user continuation pointer.
  @_semantics("tarwin.context.any")
  public var userGCSPointer: UInt64 { loadWord(ArmTrapLayout.userGCSPointer) }

  /// The interrupted user thread's POR_EL0 when FEAT_S1POE state is live,
  /// zero when the machine-wide feature gate is absent. This register is
  /// user-writable and is preserved even when the translation overlay itself
  /// is not enabled for the user half.
  @_semantics("tarwin.context.any")
  public var userPermissionOverlay: UInt64 { loadWord(ArmTrapLayout.userPermissionOverlay) }

  /// The GCSPR_EL2 this frame interrupted: the thread's kernel shadow stack,
  /// or the exception shadow stack for a nested frame. Zero unless the CPU's
  /// kernel runs on a guarded control stack. A panic backtrace reads the
  /// interrupted thread's return addresses from here.
  @_semantics("tarwin.context.any")
  public var kernelGCSPointer: UInt64 { loadWord(ArmTrapLayout.kernelGCSPointer) }

  /// One 64-bit half of an interrupted q register, in assembly save order.
  @_semantics("tarwin.context.any")
  public func vectorHalf(_ index: Int) -> UInt64? {
    guard index >= 0, index < 64 else { return nil }
    return loadWord(ArmTrapLayout.vectors + index * 8)
  }

  /// Whether the frame interrupted the kernel itself (EL2).
  @_semantics("tarwin.context.any")
  public var isKernelException: Bool { savedProgramState & 0xc == 0x8 }

  /// The program-state bits a kernel debugger may change in a stopped
  /// frame: the condition flags and the software-step bit, and for a frame
  /// that interrupted the kernel also the four exception masks. The
  /// exception level, stack selection, execution state and every control
  /// bit stay as the interrupted code had them.
  @_semantics("tarwin.context.any")
  public var debuggerProgramStateMask: UInt64 {
    let flags: UInt64 = 0xf << 28
    let step: UInt64 = 1 << 21
    let masks: UInt64 = 0xf << 6
    return isKernelException ? flags | step | masks : flags | step
  }

  /// Write one of x0...x30 on behalf of a kernel debugger that has stopped
  /// this frame (section 28.5). Unlike dispatch, a debugger may change any
  /// integer register of the code it stopped.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerRegister(_ index: Int, _ value: UInt64) -> Bool {
    guard index >= 0, index < 31 else { return false }
    storeWord(index * 8, value)
    return true
  }

  /// Move the stopped code's stack pointer. The vector exit loads it, so
  /// only an aligned stack is accepted.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerStackPointer(_ value: UInt64) -> Bool {
    guard value & 15 == 0 else { return false }
    storeWord(ArmTrapLayout.sp, value)
    return true
  }

  /// Move the stopped code's program counter to another A64 instruction.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerProgramCounter(_ value: UInt64) -> Bool {
    guard value & 3 == 0 else { return false }
    storeWord(ArmTrapLayout.elr, value)
    return true
  }

  /// Replace the debugger-writable program-state bits with those of `value`,
  /// the debugger's 32-bit view of the saved state. Refused when `value`
  /// differs from the saved state anywhere else, so a debugger cannot move
  /// the frame to another exception level or drop a control the kernel set.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerProgramState(_ value: UInt32) -> Bool {
    let saved = savedProgramState
    let mask = debuggerProgramStateMask
    let requested = UInt64(value)
    guard (requested ^ saved) & 0xffff_ffff & ~mask == 0 else { return false }
    storeWord(ArmTrapLayout.spsr, (saved & ~mask) | (requested & mask))
    return true
  }

  /// The low exception-level bits of SPSR. Zero is EL0t.
  @_semantics("tarwin.context.any")
  public var exceptionLevel: UInt8 { UInt8(savedProgramState & 0xf) }
  @_semantics("tarwin.context.any")
  public var isUserException: Bool { exceptionLevel == 0 }

  /// Interrupt mask bits preserved from the interrupted context. Entry itself
  /// runs masked; these bits describe state to restore at eret, not live DAIF.
  @_semantics("tarwin.context.any")
  public var savedInterruptMask: UInt8 { UInt8((savedProgramState >> 6) & 0xf) }

  /// Validate the fixed architectural invariants a user trap frame must have
  /// before a dispatch result may resume it. This is intentionally narrow: it
  /// proves only the frame encoding, not process memory or authority.
  @_semantics("tarwin.context.any")
  public var canResumeUser: Bool {
    isUserException && exceptionLink & 3 == 0 && stackPointer & 15 == 0
      && !exceptionSyndrome.hasReservedBits
  }
}
