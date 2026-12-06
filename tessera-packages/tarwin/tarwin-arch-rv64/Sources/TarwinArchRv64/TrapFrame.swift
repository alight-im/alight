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
  /// Kernel-entry shadow-stack pointer as delivery found it, before the
  /// dispatcher's first call consumed shadow state. Zero in a user frame.
  public static let kernelSSP = 560
  public static let size = 568
  /// Frame storage is rounded up so every embedded frame remains 16-byte
  /// aligned when another frame or kernel object follows it.
  public static let allocationSize = 576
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

  /// The user shadow-stack pointer captured at this entry, or nil for a
  /// kernel entry. It is architectural thread state across the trap, not
  /// proof that its address remains mapped or owned by the thread.
  @_semantics("tarwin.context.any")
  public var userShadowStackPointer: UInt64? {
    isUser ? loadWord(Rv64TrapLayout.userSSP) : nil
  }

  /// The kernel shadow-stack pointer as trap delivery found it, before the
  /// first dispatcher call pushed return edges of its own. nil for a user
  /// entry, whose architectural evidence is `userShadowStackPointer` instead.
  /// This is exact interrupted-context evidence for §28.3, never a shadow
  /// stack to restore over the live one during an ordinary kernel return.
  @_semantics("tarwin.context.any")
  public var kernelShadowStackPointer: UInt64? {
    isUser ? nil : loadWord(Rv64TrapLayout.kernelSSP)
  }

  /// Whether the captured user SSP has the shape a Zicfiss user return can
  /// publish: nonzero, qword-aligned and in the canonical user half for the
  /// active translation mode. Shadow-stack memory ownership and the leaf's
  /// write-only encoding remain composition proofs.
  @_semantics("tarwin.context.any")
  public func validUserShadowStack(sv57: Bool) -> Bool {
    guard let pointer = userShadowStackPointer else { return false }
    return pointer != 0 && pointer & 7 == 0 && rvCanonicalUserAddress(pointer, sv57: sv57)
  }

  /// Replace the stopped user frame's shadow-stack pointer. This deliberately
  /// narrow debugger/loader mutation refuses zero, misaligned, kernel-half and
  /// noncanonical values rather than letting a raw frame write make the next
  /// user return take a control-flow fault or run with a malformed SSP.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setUserShadowStackPointer(_ value: UInt64, sv57: Bool) -> Bool {
    guard isUser, value != 0, value & 7 == 0,
      rvCanonicalUserAddress(value, sv57: sv57)
    else { return false }
    storeWord(Rv64TrapLayout.userSSP, value)
    return true
  }

  /// Validate only fixed architectural facts required before resuming user
  /// execution: the frame returns to rv64 user mode with interrupts reopened
  /// by SRET, a canonical even program counter, a canonical aligned stack and
  /// a valid user shadow-stack pointer. This proves frame encoding, never
  /// process memory, authority or image integrity.
  @_semantics("tarwin.context.any")
  public func canResumeUser(sv57: Bool) -> Bool {
    let state = loadWord(Rv64TrapLayout.sstatus)
    let pc = loadWord(Rv64TrapLayout.sepc)
    let stack = loadWord(Rv64TrapLayout.sp)
    return isUser && state & Rv64SStatus.spie != 0
      && state & (3 << 32) == Rv64SStatus.uxl64
      && pc & 1 == 0 && rvCanonicalUserAddress(pc, sv57: sv57)
      && stack & 15 == 0 && rvCanonicalUserAddress(stack, sv57: sv57)
      && validUserShadowStack(sv57: sv57)
  }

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

  /// Apply dispatcher-proved native-probe recovery to this kernel trap frame.
  /// The recovery value already proved its landing pad canonical and aligned
  /// for the machine's translation mode when it was constructed; this
  /// operation still proves the frame's kernel origin and then performs
  /// exactly the PR-045 mutation.
  ///
  /// `sepc` and a0 are the only general frame words replaced. The exception
  /// may have arrived after an indirect branch set sstatus.SPELP but before
  /// its destination retired that expectation. The recovery pad is not that
  /// dynamic destination, so the sret must not resurrect the stale forward-edge
  /// state against it. Every other interrupted integer, stack, syndrome,
  /// floating-point, vector and control-flow state remains as delivery
  /// recorded it. Whether the target is the probe package's fixed pad and
  /// carries a Zicfilp LPAD is composition evidence outside this frame.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func resumeKernelTrap(_ recovery: RvProbeTrapRecovery) -> Bool {
    guard !isUser else { return false }
    storeWord(Rv64TrapLayout.sepc, recovery.programCounter)
    storeWord(Rv64TrapLayout.a0, recovery.argument)
    storeWord(Rv64TrapLayout.sstatus, loadWord(Rv64TrapLayout.sstatus) & ~Rv64SStatus.spelp)
    return true
  }

  /// Validate and apply native-probe recovery in one operation. Nil-shaped
  /// evidence and user-origin frames both fail without mutating the frame.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func resumeKernelTrap(
    programCounter: UInt64, argument: UInt64, sv57: Bool = false
  ) -> Bool {
    guard let recovery = RvProbeTrapRecovery(
      programCounter: programCounter, argument: argument, sv57: sv57)
    else { return false }
    return resumeKernelTrap(recovery)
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
