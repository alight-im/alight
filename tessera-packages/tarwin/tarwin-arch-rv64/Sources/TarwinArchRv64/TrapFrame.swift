/// Byte layout of a complete rv64 trap frame. General registers x1...x31 are
/// stored in architecture order at (xN - 1) * 8; x0 is hard-wired zero and is
/// intentionally absent.
public enum Rv64TrapLayout {
  public static let ra = 0, sp = 8, gp = 16, tp = 24
  public static let t0 = 32, t1 = 40, t2 = 48, s0 = 56, s1 = 64
  public static let a0 = 72, a1 = 80, a2 = 88, a3 = 96, a4 = 104, a5 = 112, a6 = 120, a7 = 128
  public static let s2 = 136, s3 = 144, s4 = 152, s5 = 160, s6 = 168, s7 = 176
  public static let s8 = 184, s9 = 192, s10 = 200, s11 = 208
  public static let t3 = 216, t4 = 224, t5 = 232, t6 = 240
  public static let sepc = 248, sstatus = 256, scause = 264, stval = 272, fcsr = 280
  public static let fromUser = 288
  public static let f0 = 296
  public static let floatingPointBytes = 256
  public static let userSSP = 552
  public static let size = 560
  public static let allocationSize = 560
  public static let alignment = 16
  public static let sstatusSPP: UInt64 = 1 << 8
  public static let sstatusSUM: UInt64 = 1 << 18
  public static let ecallFromU: UInt64 = 8
}

/// Bounded mutable view of one pinned trap frame. Storage ownership and
/// lifetime stay with composition; this type neither allocates nor copies.
@safe
public struct Rv64TrapFrame: ~Copyable {
  private let base: UnsafeMutableRawPointer

  // Invariant: Forms the pointer from a nonzero, 16-byte-aligned address;
  // nothing is read. The caller of this `@unsafe` initializer vouches the
  // address is a pinned `Rv64TrapLayout.size`-byte frame it holds exclusively
  // for this view's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(base: UInt64) {
    guard base != 0, base & UInt64(Rv64TrapLayout.alignment - 1) == 0 else { return nil }
    unsafe self.base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(base))!
  }

  // Invariant: The precondition proved an 8-byte-aligned offset whose word
  // ends inside `Rv64TrapLayout.size`, the extent the initializer's caller
  // vouched for at a 16-byte-aligned base.
  @_semantics("tarwin.context.any")
  public func loadWord(_ offset: Int) -> UInt64 {
    precondition(offset >= 0 && offset + 8 <= Rv64TrapLayout.size && offset & 7 == 0)
    return unsafe base.load(fromByteOffset: offset, as: UInt64.self)
  }

  // Invariant: The precondition proved an 8-byte-aligned offset whose word
  // ends inside `Rv64TrapLayout.size`, the extent the initializer's caller
  // vouched for at a 16-byte-aligned base.
  @_semantics("tarwin.context.any")
  public mutating func storeWord(_ offset: Int, _ value: UInt64) {
    precondition(offset >= 0 && offset + 8 <= Rv64TrapLayout.size && offset & 7 == 0)
    unsafe base.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }

  @_semantics("tarwin.context.any")
  public var isUser: Bool { loadWord(Rv64TrapLayout.sstatus) & Rv64TrapLayout.sstatusSPP == 0 }
  @_semantics("tarwin.context.any")
  public var cause: RvTrapCause { RvTrapCause(rawValue: loadWord(Rv64TrapLayout.scause)) }
  @_semantics("tarwin.context.any")
  public var trapValue: UInt64 { loadWord(Rv64TrapLayout.stval) }
  @_semantics("tarwin.context.any")
  public var softwareCheckType: RvSoftwareCheckType? {
    cause.isSoftwareCheck ? RvSoftwareCheckType(rawValue: trapValue) : nil
  }
  @_semantics("tarwin.context.any")
  public var isSystemCall: Bool { isUser && cause.isEnvironmentCallFromUser }

  /// Section 10.2 rv64 result contract: a0 status, a1 detail, a2/a3 values.
  /// An rv64 `ecall` leaves `sepc` on the trap instruction rather than after
  /// it, so publishing results also completes the architectural system-call
  /// instruction by advancing `sepc` four bytes. Without that exact step the
  /// first return would execute the same `ecall` again.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setCallResults(status: UInt64, detail: UInt64, value0: UInt64, value1: UInt64) -> Bool {
    guard isSystemCall else { return false }
    let pc = loadWord(Rv64TrapLayout.sepc)
    guard pc <= UInt64.max - 4 else { return false }
    storeWord(Rv64TrapLayout.a0, status)
    storeWord(Rv64TrapLayout.a1, detail)
    storeWord(Rv64TrapLayout.a2, value0)
    storeWord(Rv64TrapLayout.a3, value1)
    storeWord(Rv64TrapLayout.sepc, pc + 4)
    return true
  }

  /// Write one stopped integer register for the kernel debugger. `number` is
  /// the architectural x-register number; x0 is hard-wired zero and absent
  /// from the frame, so writing it is refused rather than silently dropped.
  /// x2 is the interrupted stack pointer and receives that path's alignment
  /// and canonical-half validation.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerRegister(_ number: Int, _ value: UInt64, sv57: Bool) -> Bool {
    guard number >= 1, number <= 31 else { return false }
    if number == 2 { return setDebuggerStackPointer(value, sv57: sv57) }
    storeWord((number - 1) * 8, value)
    return true
  }

  /// Set the stopped frame's interrupted stack pointer. Tarwin's kernel ABI
  /// and the rv64 user ABI both keep stacks 16-byte aligned; the address must
  /// also be canonical for the privilege level the frame will return to.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerStackPointer(_ value: UInt64, sv57: Bool) -> Bool {
    guard value & 15 == 0 else { return false }
    let valid = isUser
      ? rvCanonicalUserAddress(value, sv57: sv57)
      : rvCanonicalKernelAddress(value, sv57: sv57)
    guard valid else { return false }
    storeWord(Rv64TrapLayout.sp, value)
    return true
  }

  /// Set the stopped frame's interrupted program counter. Compressed rv64
  /// instructions make two bytes the architectural instruction alignment;
  /// the address must be canonical for the privilege level the frame will
  /// return to. This proves frame encoding, never that the destination holds
  /// valid or authorized code.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setDebuggerProgramCounter(_ value: UInt64, sv57: Bool) -> Bool {
    guard value & 1 == 0 else { return false }
    let valid = isUser
      ? rvCanonicalUserAddress(value, sv57: sv57)
      : rvCanonicalKernelAddress(value, sv57: sv57)
    guard valid else { return false }
    storeWord(Rv64TrapLayout.sepc, value)
    return true
  }
}
