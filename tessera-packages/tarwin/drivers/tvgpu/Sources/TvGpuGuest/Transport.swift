/// Geometry of the paravirtual presentation transport. The two rings may
/// occupy separate shared-memory objects; each object's owner performs the
/// single initialization before publishing either ring to its peer.
public enum TvGpuTransportLayout {
  public static let commandSlotBytes = 64
  /// The version-1 semantic receipt record is 32 bytes. Ember's user-mode
  /// queue transport carries it in a fixed 64-byte slot with the trailing
  /// 32 bytes reserved zero; receivers reject nonzero padding before parsing.
  public static let receiptPayloadBytes = 32
  public static let receiptSlotBytes = 64
  public static let minimumCapacity = 64
  public static let maximumCapacity = 65_536

  public static func validCapacity(_ capacity: Int) -> Bool {
    capacity >= minimumCapacity && capacity <= maximumCapacity
      && capacity.nonzeroBitCount == 1
  }

  public static func commandBytes(capacity: Int) -> Int? {
    guard validCapacity(capacity) else { return nil }
    return TvGpuSpscRing.byteCount(capacity: capacity, slotBytes: commandSlotBytes)
  }

  public static func receiptBytes(capacity: Int) -> Int? {
    guard validCapacity(capacity) else { return nil }
    return TvGpuSpscRing.byteCount(capacity: capacity, slotBytes: receiptSlotBytes)
  }
}

/// Memory-shape checks shared by both endpoints. The command and completion
/// rings may be disjoint subranges of one allocation, but their used control
/// or slot bytes may never overlap: writable bytes are transport evidence only
/// for one direction, and an alias would let one endpoint corrupt the other.
private enum TvGpuTransportMemory {
  static func usedRange(
    _ memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int
  ) -> (base: UInt, bytes: UInt)? {
    guard let base = memory.baseAddress,
      let bytes = TvGpuSpscRing.byteCount(capacity: capacity, slotBytes: slotBytes),
      memory.count >= bytes
    else { return nil }
    return (UInt(bitPattern: base), UInt(bytes))
  }

  static func disjoint(
    commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandCapacity: Int,
    receiptCapacity: Int
  ) -> Bool {
    guard let command = usedRange(
      commandMemory, capacity: commandCapacity,
      slotBytes: TvGpuTransportLayout.commandSlotBytes),
      let receipt = usedRange(
        receiptMemory, capacity: receiptCapacity,
        slotBytes: TvGpuTransportLayout.receiptSlotBytes)
    else { return false }
    if command.base <= receipt.base {
      return receipt.base - command.base >= command.bytes
    }
    return command.base - receipt.base >= receipt.bytes
  }
}

/// The guest side of the fixed two-ring transport. It is the only command
/// producer and the only receipt consumer. Doorbell and interrupt generation
/// remain properties of the device binding that owns the shared memory.
public struct TvGpuGuestEndpoint: ~Copyable {
  private var commands: TvGpuSpscRing
  private var receipts: TvGpuSpscRing

  public static func initialize(
    commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandCapacity: Int,
    receiptCapacity: Int
  ) -> Self? {
    guard TvGpuTransportLayout.validCapacity(commandCapacity),
      TvGpuTransportLayout.validCapacity(receiptCapacity),
      TvGpuTransportMemory.disjoint(
        commandMemory: commandMemory, receiptMemory: receiptMemory,
        commandCapacity: commandCapacity, receiptCapacity: receiptCapacity),
      let commands = TvGpuSpscRing.initialize(
        memory: commandMemory, capacity: commandCapacity,
        slotBytes: TvGpuTransportLayout.commandSlotBytes, role: .producer),
      let receipts = TvGpuSpscRing.initialize(
        memory: receiptMemory, capacity: receiptCapacity,
        slotBytes: TvGpuTransportLayout.receiptSlotBytes, role: .consumer)
    else { return nil }
    return Self(commands: commands, receipts: receipts)
  }

  public init?(
    openingCommandMemory commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandCapacity: Int,
    receiptCapacity: Int
  ) {
    guard TvGpuTransportLayout.validCapacity(commandCapacity),
      TvGpuTransportLayout.validCapacity(receiptCapacity),
      TvGpuTransportMemory.disjoint(
        commandMemory: commandMemory, receiptMemory: receiptMemory,
        commandCapacity: commandCapacity, receiptCapacity: receiptCapacity),
      let commands = TvGpuSpscRing(
        opening: commandMemory, capacity: commandCapacity,
        slotBytes: TvGpuTransportLayout.commandSlotBytes, role: .producer),
      let receipts = TvGpuSpscRing(
        opening: receiptMemory, capacity: receiptCapacity,
        slotBytes: TvGpuTransportLayout.receiptSlotBytes, role: .consumer)
    else { return nil }
    self.init(commands: commands, receipts: receipts)
  }

  private init(commands: consuming TvGpuSpscRing, receipts: consuming TvGpuSpscRing) {
    self.commands = commands
    self.receipts = receipts
  }

  /// Copy one encoded 64-byte presentation command into shared memory.
  /// `.full` is definite non-submission; `.malformed` or `.violation` did not
  /// publish the command either, but makes this binding unusable and must
  /// quarantine the lane rather than being retried as ordinary fullness.
  public mutating func submitCommand(_ bytes: UnsafeRawBufferPointer) -> TvGpuRingWrite {
    commands.write(bytes)
  }

  /// Copy out one 64-byte completion slot. `.empty` means none was
  /// published; `.violation` is transport corruption. The 32-byte payload and
  /// reserved zero padding are validated only after this private copy.
  public mutating func pollReceipt(into bytes: UnsafeMutableRawBufferPointer) -> TvGpuRingRead {
    receipts.read(into: bytes)
  }
}

/// The paravirtual-device side of the same transport. It is the only command
/// consumer and receipt producer. It must ring the guest interrupt only after
/// release publication performed by `complete`, and must not interpret bytes
/// still inside shared memory.
public struct TvGpuDeviceEndpoint: ~Copyable {
  private var commands: TvGpuSpscRing
  private var receipts: TvGpuSpscRing

  /// First initialization when the paravirtual-device side creates the
  /// shared pages. Exactly one side performs initialization before the peer
  /// opens them; this does not perform any doorbell or interrupt operation.
  public static func initialize(
    commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandCapacity: Int,
    receiptCapacity: Int
  ) -> Self? {
    guard TvGpuTransportLayout.validCapacity(commandCapacity),
      TvGpuTransportLayout.validCapacity(receiptCapacity),
      TvGpuTransportMemory.disjoint(
        commandMemory: commandMemory, receiptMemory: receiptMemory,
        commandCapacity: commandCapacity, receiptCapacity: receiptCapacity),
      let commands = TvGpuSpscRing.initialize(
        memory: commandMemory, capacity: commandCapacity,
        slotBytes: TvGpuTransportLayout.commandSlotBytes, role: .consumer),
      let receipts = TvGpuSpscRing.initialize(
        memory: receiptMemory, capacity: receiptCapacity,
        slotBytes: TvGpuTransportLayout.receiptSlotBytes, role: .producer)
    else { return nil }
    return Self(commands: commands, receipts: receipts)
  }

  public init?(
    openingCommandMemory commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandCapacity: Int,
    receiptCapacity: Int
  ) {
    guard TvGpuTransportLayout.validCapacity(commandCapacity),
      TvGpuTransportLayout.validCapacity(receiptCapacity),
      TvGpuTransportMemory.disjoint(
        commandMemory: commandMemory, receiptMemory: receiptMemory,
        commandCapacity: commandCapacity, receiptCapacity: receiptCapacity),
      let commands = TvGpuSpscRing(
        opening: commandMemory, capacity: commandCapacity,
        slotBytes: TvGpuTransportLayout.commandSlotBytes, role: .consumer),
      let receipts = TvGpuSpscRing(
        opening: receiptMemory, capacity: receiptCapacity,
        slotBytes: TvGpuTransportLayout.receiptSlotBytes, role: .producer)
    else { return nil }
    self.init(commands: commands, receipts: receipts)
  }

  private init(commands: consuming TvGpuSpscRing, receipts: consuming TvGpuSpscRing) {
    self.commands = commands
    self.receipts = receipts
  }

  /// Copy out the oldest 64-byte command. Validate the copy before using any
  /// field; `.copied` is transport evidence, not command validation.
  public mutating func pollCommand(into bytes: UnsafeMutableRawBufferPointer) -> TvGpuRingRead {
    commands.read(into: bytes)
  }

  /// Copy one encoded zero-padded 64-byte completion slot into shared memory.
  /// The caller owns the trusted phase transition and the subsequent
  /// interrupt or doorbell.
  public mutating func complete(_ bytes: UnsafeRawBufferPointer) -> TvGpuRingWrite {
    receipts.write(bytes)
  }
}
