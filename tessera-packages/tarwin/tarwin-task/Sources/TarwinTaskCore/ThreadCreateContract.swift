public enum NewThreadPhase: UInt8, Equatable, Sendable {
  case suspended, started
}

public struct ThreadCreateContract: Equatable, Sendable {
  public let isa: TaskISA
  public let entry, argument, stackPointer, tcb: UInt64
  public let userStackBase, userStackBytes, userGuardBytes: UInt64
  public let shadowStackBytes: UInt64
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
    kernelStackBytes: UInt64,
    kernelGuardBelow: Bool,
    kernelShadowStackBytes: UInt64
  ) {
    let page = isa.pageSize
    guard userStackBase % page == 0, userStackBytes != 0, userStackBytes % page == 0,
      userStackBytes <= UInt64.max - userStackBase,
      userGuardBytes >= 64 * 1024, userGuardBytes % page == 0, userGuardBelow,
      userStackBase >= userGuardBytes,
      shadowStackBytes == Self.requiredShadowStackBytes(forStack: userStackBytes, isa: isa),
      shadowGuardBelow, shadowGuardAbove,
      kernelStackBytes == Self.requiredKernelStackBytes(for: isa), kernelGuardBelow,
      kernelShadowStackBytes != 0, kernelShadowStackBytes % page == 0,
      tcb % 64 == 0,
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
    self.shadowStackBytes = shadowStackBytes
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
