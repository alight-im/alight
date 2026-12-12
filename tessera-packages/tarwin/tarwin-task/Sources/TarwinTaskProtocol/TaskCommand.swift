import TarwinTaskCore

/// The validated thread-policy value carried by command opcode 14. Policy one
/// owns a canonical realtime contract, so invalid computation, constraint or
/// period triples are unrepresentable in commands constructed in-process. The
/// non-realtime classes carry no scalar triple on the wire or in this value.
public enum TaskThreadPolicy: Equatable, Sendable {
  case userInteractive
  case realtime(ThreadRealtimeContract)
  case `default`
  case background
  case userInitiated
  case utility

  /// Decode one wire policy number and its three scalar realtime fields.
  /// Non-realtime classes are exact only when all three fields are zero;
  /// realtime uses the task owner's canonical scalar assessment rather than a
  /// transport-local copy of its ordering rules.
  public init?(
    wireValue: UInt32,
    periodNanos: UInt64,
    computationNanos: UInt64,
    constraintNanos: UInt64
  ) {
    if wireValue == 1 {
      guard case .valid(let contract) = ThreadRealtimeContract.assess(
        period: periodNanos, computation: computationNanos, constraint: constraintNanos)
      else { return nil }
      self = .realtime(contract)
      return
    }
    guard periodNanos == 0, computationNanos == 0, constraintNanos == 0 else { return nil }
    switch wireValue {
    case 0: self = .userInteractive
    case 2: self = .default
    case 3: self = .background
    case 4: self = .userInitiated
    case 5: self = .utility
    default: return nil
    }
  }

  public var wireValue: UInt32 {
    switch self {
    case .userInteractive: 0
    case .realtime: 1
    case .default: 2
    case .background: 3
    case .userInitiated: 4
    case .utility: 5
    }
  }

  public var realtimeContract: ThreadRealtimeContract? {
    guard case .realtime(let contract) = self else { return nil }
    return contract
  }
}

/// The Mach header and any memory-entry descriptor precede this payload.
public enum TaskCommand: Sendable {
  case map(TaskMapping)
  case protect(address: UInt64, length: UInt64, protection: UInt32)
  case unmap(address: UInt64, length: UInt64)
  case createThread(id: UInt64, entry: UInt64, argument: UInt64, stack: UInt64, tls: UInt64)
  case setThreadState(id: UInt64, state: TaskThreadState)
  case suspendThread(id: UInt64)
  case resumeThread(id: UInt64)
  case terminateThread(id: UInt64)
  case setThreadPolicy(id: UInt64, policy: TaskThreadPolicy)
  case terminate
  case snapshot(address: UInt64, size: UInt64)
  case threadIdentity(id: UInt64)
  case readMemory(address: UInt64, size: UInt64)
  case writeMemory(address: UInt64, data: TaskMemoryWrite)

  public enum Opcode: UInt32, Sendable {
    case map = 1
    case protect = 2
    case unmap = 3
    case createThread = 4
    case setThreadState = 5
    case suspendThread = 6
    case resumeThread = 7
    case terminateThread = 13
    case setThreadPolicy = 14
    case terminate = 8
    case snapshot = 9
    case threadIdentity = 10
    case readMemory = 11
    case writeMemory = 12

    /// Fixed prefix size; inline write data follows this prefix.
    public var byteCount: Int {
      switch self {
      case .map: 40
      case .protect: 32
      case .unmap, .snapshot, .readMemory, .writeMemory: 24
      case .createThread: 48
      case .setThreadState: 288
      case .suspendThread, .resumeThread, .threadIdentity, .terminateThread: 16
      case .setThreadPolicy: 48
      case .terminate: 8
      }
    }

    public var carriesMemoryEntry: Bool { self == .map }
  }

  public static let version: UInt32 = 3
  public static let messageID: Int32 = 0x5457_0101
  public static let maximumByteCount = 288

  public var opcode: Opcode {
    switch self {
    case .map: .map
    case .protect: .protect
    case .unmap: .unmap
    case .createThread: .createThread
    case .setThreadState: .setThreadState
    case .suspendThread: .suspendThread
    case .resumeThread: .resumeThread
    case .terminateThread: .terminateThread
    case .setThreadPolicy: .setThreadPolicy
    case .terminate: .terminate
    case .snapshot: .snapshot
    case .threadIdentity: .threadIdentity
    case .readMemory: .readMemory
    case .writeMemory: .writeMemory
    }
  }

  public var payloadByteCount: Int {
    if case .writeMemory(_, .inline(let data)) = self {
      return opcode.byteCount + TaskMemoryBytes.paddedCount(data.count)
    }
    return opcode.byteCount
  }

  public var carriesMemoryEntry: Bool {
    switch self {
    case .readMemory(_, let size): size > TaskMemoryTransfer.inlineLimit
    case .writeMemory(_, .staged): true
    default: opcode.carriesMemoryEntry
    }
  }

  public init?(decoding bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= 8, read32(bytes, 0) == Self.version,
      let opcode = Opcode(rawValue: read32(bytes, 4)), bytes.count >= opcode.byteCount,
      opcode == .writeMemory || bytes.count == opcode.byteCount
    else { return nil }

    switch opcode {
    case .map:
      let flags = read32(bytes, 36)
      guard flags <= 1 else { return nil }
      self = .map(TaskMapping(
        address: read64(bytes, 8), length: read64(bytes, 16), offset: read64(bytes, 24),
        protection: read32(bytes, 32), copy: flags == 1))
    case .protect:
      guard read32(bytes, 28) == 0 else { return nil }
      self = .protect(
        address: read64(bytes, 8), length: read64(bytes, 16), protection: read32(bytes, 24))
    case .unmap:
      self = .unmap(address: read64(bytes, 8), length: read64(bytes, 16))
    case .createThread:
      self = .createThread(
        id: read64(bytes, 8), entry: read64(bytes, 16), argument: read64(bytes, 24),
        stack: read64(bytes, 32), tls: read64(bytes, 40))
    case .setThreadState:
      guard read32(bytes, 284) == 0 else { return nil }
      var registers = InlineArray<31, UInt64>(repeating: 0)
      for i in 0..<31 { registers[i] = read64(bytes, 16 + 8 * i) }
      self = .setThreadState(
        id: read64(bytes, 8), state: TaskThreadState(
          registers: registers, stack: read64(bytes, 264), pc: read64(bytes, 272),
          cpsr: read32(bytes, 280)))
    case .suspendThread:
      self = .suspendThread(id: read64(bytes, 8))
    case .resumeThread:
      self = .resumeThread(id: read64(bytes, 8))
    case .terminateThread:
      self = .terminateThread(id: read64(bytes, 8))
    case .setThreadPolicy:
      let policy = read32(bytes, 16)
      let realtimeBytes = UnsafeRawBufferPointer(rebasing: bytes.dropFirst(24))
      guard read32(bytes, 20) == 0 else { return nil }
      let threadPolicy: TaskThreadPolicy
      if policy == 1 {
        guard case .valid(let contract) = ThreadRealtimePolicyWire.parse(realtimeBytes)
        else { return nil }
        threadPolicy = .realtime(contract)
      } else {
        guard realtimeBytes.allSatisfy({ $0 == 0 }),
          let decoded = TaskThreadPolicy(
            wireValue: policy, periodNanos: 0, computationNanos: 0, constraintNanos: 0)
        else { return nil }
        threadPolicy = decoded
      }
      self = .setThreadPolicy(id: read64(bytes, 8), policy: threadPolicy)
    case .terminate:
      self = .terminate
    case .snapshot:
      self = .snapshot(address: read64(bytes, 8), size: read64(bytes, 16))
    case .threadIdentity:
      self = .threadIdentity(id: read64(bytes, 8))
    case .readMemory:
      let size = read64(bytes, 16)
      guard size > 0, size <= TaskMemoryTransfer.maximumSize else { return nil }
      self = .readMemory(address: read64(bytes, 8), size: size)
    case .writeMemory:
      let address = read64(bytes, 8)
      let size = read64(bytes, 16)
      if size > TaskMemoryTransfer.inlineLimit {
        guard size <= TaskMemoryTransfer.maximumSize, bytes.count == opcode.byteCount else { return nil }
        self = .writeMemory(address: address, data: .staged(size: size))
      } else {
        guard let data = TaskMemoryBytes(
          decoding: UnsafeRawBufferPointer(rebasing: bytes.dropFirst(opcode.byteCount)), count: size)
        else { return nil }
        self = .writeMemory(address: address, data: .inline(data))
      }
    }
  }

  /// Encodes into the exact payload slice; no Mach padding or trailer is included.
  public func encode(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    let opcode = self.opcode
    guard bytes.count == payloadByteCount else { return false }
    write(Self.version, bytes, 0)
    write(opcode.rawValue, bytes, 4)

    switch self {
    case .map(let mapping):
      write(mapping.address, bytes, 8)
      write(mapping.length, bytes, 16)
      write(mapping.offset, bytes, 24)
      write(mapping.protection, bytes, 32)
      write(UInt32(mapping.copy ? 1 : 0), bytes, 36)
    case .protect(let address, let length, let protection):
      write(address, bytes, 8)
      write(length, bytes, 16)
      write(protection, bytes, 24)
      write(UInt32(0), bytes, 28)
    case .unmap(let address, let length), .snapshot(let address, let length):
      write(address, bytes, 8)
      write(length, bytes, 16)
    case .createThread(let id, let entry, let argument, let stack, let tls):
      write(id, bytes, 8)
      write(entry, bytes, 16)
      write(argument, bytes, 24)
      write(stack, bytes, 32)
      write(tls, bytes, 40)
    case .setThreadState(let id, let state):
      write(id, bytes, 8)
      for i in 0..<31 { write(state.registers[i], bytes, 16 + 8 * i) }
      write(state.stack, bytes, 264)
      write(state.pc, bytes, 272)
      write(state.cpsr, bytes, 280)
      write(UInt32(0), bytes, 284)
    case .suspendThread(let id), .resumeThread(let id), .threadIdentity(let id), .terminateThread(let id):
      write(id, bytes, 8)
    case .setThreadPolicy(let id, let policy):
      write(id, bytes, 8)
      write(policy.wireValue, bytes, 16)
      write(UInt32(0), bytes, 20)
      if let realtime = policy.realtimeContract {
        guard ThreadRealtimePolicyWire.write(
          realtime, into: UnsafeMutableRawBufferPointer(rebasing: bytes.dropFirst(24)))
        else { return false }
      } else {
        write(UInt64(0), bytes, 24)
        write(UInt64(0), bytes, 32)
        write(UInt64(0), bytes, 40)
      }
    case .readMemory(let address, let size), .writeMemory(let address, .staged(let size)):
      guard size > 0, size <= TaskMemoryTransfer.maximumSize,
        opcode == .readMemory || size > TaskMemoryTransfer.inlineLimit
      else { return false }
      write(address, bytes, 8)
      write(size, bytes, 16)
    case .writeMemory(let address, .inline(let data)):
      write(address, bytes, 8)
      write(UInt64(data.count), bytes, 16)
      data.encode(into: UnsafeMutableRawBufferPointer(rebasing: bytes.dropFirst(opcode.byteCount)))
    case .terminate:
      break
    }
    return true
  }
}

public struct TaskMapping: Sendable {
  public let address, length, offset: UInt64
  public let protection: UInt32
  public let copy: Bool

  public init(address: UInt64, length: UInt64, offset: UInt64, protection: UInt32, copy: Bool) {
    self.address = address
    self.length = length
    self.offset = offset
    self.protection = protection
    self.copy = copy
  }
}

public struct TaskThreadState: Sendable {
  public let registers: InlineArray<31, UInt64>
  public let stack, pc: UInt64
  public let cpsr: UInt32

  public init(registers: InlineArray<31, UInt64>, stack: UInt64, pc: UInt64, cpsr: UInt32) {
    self.registers = registers
    self.stack = stack
    self.pc = pc
    self.cpsr = cpsr
  }
}

public struct TaskCommandReply: Sendable {
  public static let messageID: Int32 = 0x5457_0102
  public static let byteCount = 8
  public static let threadIdentityByteCount = 16
  public let status: Int32
  /// An owned send right on a successful snapshot reply. The caller deallocates it.
  public let memoryEntry: UInt32?
  public let kernelThreadID: UInt64?
  public let data: TaskMemoryBytes?
  public var payloadByteCount: Int {
    if let data { return 16 + TaskMemoryBytes.paddedCount(data.count) }
    return kernelThreadID == nil ? Self.byteCount : Self.threadIdentityByteCount
  }

  public init(status: Int32, memoryEntry: UInt32? = nil, kernelThreadID: UInt64? = nil,
    data: TaskMemoryBytes? = nil
  ) {
    self.status = status
    self.memoryEntry = memoryEntry
    self.kernelThreadID = kernelThreadID
    self.data = data
  }

  public init?(decoding bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= Self.byteCount, read32(bytes, 0) == TaskCommand.version else { return nil }
    let status = Int32(bitPattern: read32(bytes, 4))
    if bytes.count > Self.threadIdentityByteCount {
      guard status == 0, let data = TaskMemoryBytes(
        decoding: UnsafeRawBufferPointer(rebasing: bytes.dropFirst(16)), count: read64(bytes, 8))
      else { return nil }
      self.init(status: status, data: data)
      return
    }
    guard bytes.count == Self.byteCount || bytes.count == Self.threadIdentityByteCount else { return nil }
    let thread = bytes.count == Self.threadIdentityByteCount ? read64(bytes, 8) : nil
    guard thread == nil || (status == 0 && thread != 0) else { return nil }
    self.init(status: status, kernelThreadID: thread)
  }

  public func encode(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count == payloadByteCount,
      kernelThreadID == nil || (status == 0 && kernelThreadID != 0 && memoryEntry == nil && data == nil),
      data == nil || (status == 0 && memoryEntry == nil)
    else { return false }
    write(TaskCommand.version, bytes, 0)
    write(UInt32(bitPattern: status), bytes, 4)
    if let kernelThreadID { write(kernelThreadID, bytes, 8) }
    if let data {
      write(UInt64(data.count), bytes, 8)
      data.encode(into: UnsafeMutableRawBufferPointer(rebasing: bytes.dropFirst(16)))
    }
    return true
  }
}

private func read32(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
  UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
}

private func read64(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
}

private func write<T: FixedWidthInteger>(
  _ word: T, _ bytes: UnsafeMutableRawBufferPointer, _ offset: Int
) {
  for i in 0..<MemoryLayout<T>.size {
    bytes[offset + i] = UInt8(truncatingIfNeeded: word >> (8 * i))
  }
}
