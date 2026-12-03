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

  // Invariant: Only `setCallResults` calls this, with `X64TrapLayout`
  // register offsets below `X64TrapLayout.allocationSize`, which the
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

  /// Update the four syscall result registers exactly as §10.2 requires:
  /// rax status, rdx detail, rsi and rdi values.  No other frame mutation is
  /// offered by this bounded interface.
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

  /// Validate only fixed architectural facts required before resuming user
  /// execution.  This proves frame encoding, never process memory, authority,
  /// CET user state or image integrity.
  @_semantics("tarwin.context.any")
  public func canResumeUser(la57: Bool) -> Bool {
    isUserException && codeSegment & 3 == 3 && stackSegment & 3 == 3
      && flags & 2 == 2 && x64CanonicalUserAddress(instructionPointer, la57: la57)
      && x64CanonicalUserAddress(integerRegister(7) ?? 0, la57: la57)
  }
}

/// Whether `address` is canonical in the low user half.  The null guard keeps
/// every Tarwin user mapping at or above 2^32 regardless of paging level.
@_semantics("tarwin.context.any")
public func x64CanonicalUserAddress(_ address: UInt64, la57: Bool) -> Bool {
  address >= UInt64(1) << 32 && address < UInt64(1) << (la57 ? 56 : 47)
}
