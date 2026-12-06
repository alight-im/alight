public enum FirstEntryValidation: Equatable, Sendable {
  public static let tag: UInt32 = 0x4d3e_7643
  public static let type = "fn(i64) -> never abi(c)"

  public static func validate(
    isa: TaskISA, executableRX: UnsafeRawBufferPointer, entryOffset: Int
  ) -> Bool {
    guard entryOffset >= 0, entryOffset % 16 == 0,
      executableRX.count >= 4, entryOffset <= executableRX.count - 4
    else { return false }
    func byte(_ offset: Int) -> UInt8 { executableRX[offset] }
    func wordAt(_ offset: Int) -> UInt32 {
      UInt32(byte(offset)) | UInt32(byte(offset + 1)) << 8
        | UInt32(byte(offset + 2)) << 16 | UInt32(byte(offset + 3)) << 24
    }
    switch isa {
    case .aarch64:
      guard entryOffset >= 4, wordAt(entryOffset - 4) == tag else { return false }
      return wordAt(entryOffset) == 0xd503_245f
    case .x64:
      guard entryOffset >= 5, byte(entryOffset - 5) == 0xb8,
        wordAt(entryOffset - 4) == tag
      else { return false }
      return byte(entryOffset) == 0xf3 && byte(entryOffset + 1) == 0x0f
        && byte(entryOffset + 2) == 0x1e && byte(entryOffset + 3) == 0xfa
    case .rv64:
      guard entryOffset >= 4, wordAt(entryOffset - 4) == tag else { return false }
      return wordAt(entryOffset) == (UInt32(tag & 0x000f_ffff) << 12) | 0x17
    }
  }
}

public struct AArch64FirstEntryFrame: Equatable, Sendable {
  public let entry, channel, stack, tcb: UInt64
  public let userShadowStack: UserShadowStackProof
  /// Whether the first user return enters with GCS active. False is meaningful
  /// only when process launch admission proved that FEAT_GCS is absent; the
  /// launch validator binds this value to that immutable process configuration.
  public let guardedControlStack: Bool
  public let generalRegisters: InlineArray<31, UInt64>
  public let zeroedFloatingPointAndVectorState = true

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.entry == rhs.entry, lhs.channel == rhs.channel, lhs.stack == rhs.stack,
      lhs.tcb == rhs.tcb, lhs.userShadowStack == rhs.userShadowStack,
      lhs.guardedControlStack == rhs.guardedControlStack
    else { return false }
    for i in 0..<31 where lhs.generalRegisters[i] != rhs.generalRegisters[i] { return false }
    return true
  }

  public init?(
    entry: UInt64, channel: UInt64, stack: UInt64, tcb: UInt64,
    processKeysInstalled: Bool, guardedControlStack: Bool,
    userShadowStack: UserShadowStackProof
  ) {
    guard entry % 16 == 0, channel != 0, stack % 16 == 0, tcb % 64 == 0,
      processKeysInstalled
    else { return nil }
    self.entry = entry
    self.channel = channel
    self.stack = stack
    self.tcb = tcb
    self.userShadowStack = userShadowStack
    self.guardedControlStack = guardedControlStack
    var registers = InlineArray<31, UInt64>(repeating: 0)
    registers[0] = channel
    generalRegisters = registers
  }
}

public struct X64FirstEntryFrame: Equatable, Sendable {
  public let entry, channel, stack, tcb: UInt64
  public let userShadowStack: UserShadowStackProof
  public let rdi, rsp, fsBase: UInt64
  public let zeroedGeneralRegisters = true
  public let zeroedFloatingPointAndVectorState = true

  public init?(
    entry: UInt64, channel: UInt64, stack: UInt64, tcb: UInt64,
    ibtActive: Bool, shadowStackActive: Bool,
    userShadowStack: UserShadowStackProof
  ) {
    guard entry % 16 == 0, channel != 0, stack % 16 == 8, tcb % 64 == 0,
      ibtActive, shadowStackActive
    else { return nil }
    self.entry = entry
    self.channel = channel
    self.stack = stack
    self.tcb = tcb
    self.userShadowStack = userShadowStack
    rdi = channel
    rsp = stack
    fsBase = tcb
  }
}

public struct Rv64FirstEntryFrame: Equatable, Sendable {
  public let entry, channel, stack, tcb, t2: UInt64
  public let userShadowStack: UserShadowStackProof
  public let zeroedGeneralRegisters = true
  public let zeroedFloatingPointAndVectorState = true

  public init?(
    entry: UInt64, channel: UInt64, stack: UInt64, tcb: UInt64,
    zicfilpActive: Bool, zicfissActive: Bool,
    userShadowStack: UserShadowStackProof
  ) {
    guard entry % 16 == 0, channel != 0, stack % 16 == 0, tcb % 64 == 0,
      zicfilpActive, zicfissActive
    else { return nil }
    self.entry = entry
    self.channel = channel
    self.stack = stack
    self.tcb = tcb
    self.userShadowStack = userShadowStack
    let label = UInt32(FirstEntryValidation.tag & 0x000f_ffff) &<< 12
    t2 = UInt64(bitPattern: Int64(Int32(bitPattern: label)))
  }
}
