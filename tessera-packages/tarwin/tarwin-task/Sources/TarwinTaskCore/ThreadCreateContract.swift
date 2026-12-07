public enum NewThreadPhase: UInt8, Equatable, Sendable {
  case suspended, started
}

/// Proof that one user shadow-stack allocation belongs to this thread alone
/// and is guarded on both sides. The allocation address remains architecture
/// state; this contract carries the ownership and guard proof, not a layout.
public struct UserShadowStackProof: Equatable, Sendable {
  public let bytes: UInt64
  public let privateToThread: Bool
  public let guardBelow: Bool
  public let guardAbove: Bool

  public init?(bytes: UInt64, privateToThread: Bool, guardBelow: Bool, guardAbove: Bool) {
    guard bytes != 0, privateToThread, guardBelow, guardAbove else { return nil }
    self.bytes = bytes
    self.privateToThread = privateToThread
    self.guardBelow = guardBelow
    self.guardAbove = guardAbove
  }
}

public struct ThreadCreateContract: Equatable, Sendable {
  public let isa: TaskISA
  public let entry, argument, stackPointer, tcb: UInt64
  public let userStackBase, userStackBytes, userGuardBytes: UInt64
  public let userShadowStack: UserShadowStackProof
  public var shadowStackBytes: UInt64 { userShadowStack.bytes }
  public let kernelStackBytes: UInt64
  public let kernelShadowStackBytes: UInt64
  public private(set) var phase: NewThreadPhase

  public static func requiredShadowStackBytes(forStack bytes: UInt64, isa: TaskISA) -> UInt64? {
    guard bytes != 0 else { return nil }
    let eighth = bytes / 8 + (bytes % 8 == 0 ? 0 : 1)
    let minimum = UInt64(16 * 1024)
    let unaligned = max(eighth, minimum)
    let page = isa.pageSize
    guard unaligned <= UInt64.max - (page - 1) else { return nil }
    return (unaligned + page - 1) / page * page
  }

  public static func requiredKernelStackBytes(for isa: TaskISA) -> UInt64 {
    isa == .aarch64 ? 32 * 1024 : 24 * 1024
  }

  /// Whether `tcb` can name the thread-control byte of this geometry. The
  /// control block itself is variable architectural/runtime state, so the
  /// contract proves the point is nonzero, aligned and outside both the user
  /// stack and its contiguous guard; the memory owner separately proves the
  /// whole control-block extent is valid user data before publication or
  /// replacement. The end of the stack is valid because the user-stack range
  /// is exclusive and spawn layouts put control storage immediately after it.
  public static func validThreadControlBlock(
    _ tcb: UInt64, userStackBase: UInt64, userStackBytes: UInt64, userGuardBytes: UInt64
  ) -> Bool {
    guard tcb != 0, tcb % 64 == 0,
      userStackBytes <= UInt64.max - userStackBase,
      userStackBase >= userGuardBytes
    else { return false }
    let guardBase = userStackBase - userGuardBytes
    let stackEnd = userStackBase + userStackBytes
    return tcb < guardBase || tcb >= stackEnd
  }

  /// Instance form of the creation-geometry TCB predicate, used by runtime
  /// replacement after the immutable geometry has been validated.
  public func validReplacementThreadControlBlock(_ tcb: UInt64) -> Bool {
    Self.validThreadControlBlock(
      tcb, userStackBase: userStackBase, userStackBytes: userStackBytes,
      userGuardBytes: userGuardBytes)
  }

  public init?(
    isa: TaskISA,
    entry: UInt64,
    argument: UInt64,
    stackPointer: UInt64,
    tcb: UInt64,
    userStackBase: UInt64,
    userStackBytes: UInt64,
    userGuardBytes: UInt64,
    userGuardBelow: Bool,
    shadowStackBytes: UInt64,
    shadowGuardBelow: Bool,
    shadowGuardAbove: Bool,
    userShadowStackPrivate: Bool,
    kernelStackBytes: UInt64,
    kernelGuardBelow: Bool,
    kernelShadowStackBytes: UInt64
  ) {
    let page = isa.pageSize
    guard let userShadowStack = UserShadowStackProof(
      bytes: shadowStackBytes, privateToThread: userShadowStackPrivate,
      guardBelow: shadowGuardBelow, guardAbove: shadowGuardAbove),
      userStackBase % page == 0, userStackBytes != 0, userStackBytes % page == 0,
      userStackBytes <= UInt64.max - userStackBase,
      userGuardBytes >= 64 * 1024, userGuardBytes % page == 0, userGuardBelow,
      userStackBase >= userGuardBytes,
      shadowStackBytes == Self.requiredShadowStackBytes(forStack: userStackBytes, isa: isa),
      kernelStackBytes == Self.requiredKernelStackBytes(for: isa), kernelGuardBelow,
      kernelShadowStackBytes != 0, kernelShadowStackBytes % page == 0,
      Self.validThreadControlBlock(
        tcb, userStackBase: userStackBase, userStackBytes: userStackBytes,
        userGuardBytes: userGuardBytes),
      stackPointer >= userStackBase,
      stackPointer <= userStackBase + userStackBytes
    else { return nil }
    switch isa {
    case .aarch64, .rv64:
      guard stackPointer % 16 == 0 else { return nil }
    case .x64:
      guard stackPointer % 16 == 8 else { return nil }
    }
    self.isa = isa
    self.entry = entry
    self.argument = argument
    self.stackPointer = stackPointer
    self.tcb = tcb
    self.userStackBase = userStackBase
    self.userStackBytes = userStackBytes
    self.userGuardBytes = userGuardBytes
    self.userShadowStack = userShadowStack
    self.kernelStackBytes = kernelStackBytes
    self.kernelShadowStackBytes = kernelShadowStackBytes
    phase = .suspended
  }

  public mutating func start() -> Bool {
    guard phase == .suspended else { return false }
    phase = .started
    return true
  }
}
