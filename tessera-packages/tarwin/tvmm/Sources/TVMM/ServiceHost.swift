/// Machine-embedding operations shared by service-backed virtio devices.
///
/// The closure values are the composition root's machine boundary. Queue and
/// payload pins cover exactly the caller-supplied guest ranges; interrupt
/// operations belong to the machine's interrupt controller; continuation
/// scheduling runs device work later on the serialized machine lane, never by
/// reentering the device method that asked for it. Unless an operation says
/// otherwise, it is called on that lane.
public struct VirtioServiceOperations {
  public var pinQueue: (Int, SplitQueueLayout) -> Bool
  public var resetQueues: () -> Bool
  public var setBusMaster: (Bool) -> Bool
  /// Validate one payload span and establish the memory ownership the machine
  /// requires. In the reference hosted machines all RAM is pinned for the
  /// machine's life, so successful validation is also retention for both a
  /// synchronous transfer and a later virtio-gpu backing attachment.
  public var validatePayload: (Segment) -> Bool
  public var readByte: (UInt64) -> UInt8
  public var writeByte: (UInt64, UInt8) -> Void
  public var scheduleContinuation: (Int) -> Void
  public var injectInterrupt: (UInt64, UInt32) -> Bool
  public var setInterruptLine: (Bool) -> Void

  public init(
    pinQueue: @escaping (Int, SplitQueueLayout) -> Bool,
    resetQueues: @escaping () -> Bool,
    setBusMaster: @escaping (Bool) -> Bool,
    validatePayload: @escaping (Segment) -> Bool,
    readByte: @escaping (UInt64) -> UInt8,
    writeByte: @escaping (UInt64, UInt8) -> Void,
    scheduleContinuation: @escaping (Int) -> Void,
    injectInterrupt: @escaping (UInt64, UInt32) -> Bool,
    setInterruptLine: @escaping (Bool) -> Void
  ) {
    self.pinQueue = pinQueue
    self.resetQueues = resetQueues
    self.setBusMaster = setBusMaster
    self.validatePayload = validatePayload
    self.readByte = readByte
    self.writeByte = writeByte
    self.scheduleContinuation = scheduleContinuation
    self.injectInterrupt = injectInterrupt
    self.setInterruptLine = setInterruptLine
  }
}

/// Queue-memory and machine-boundary implementation common to service-backed
/// device adapters. It deliberately contains no device policy: the adapter
/// for each device decides when continuation and readiness mean work may be
/// retried.
public class VirtioServiceHost: PinnedQueueMemory {
  public let ram: GuestAperture
  let memory: any PinnedQueueMemory
  let operations: VirtioServiceOperations

  public init(ram: GuestAperture, memory: any PinnedQueueMemory, operations: VirtioServiceOperations) {
    self.ram = ram
    self.memory = memory
    self.operations = operations
  }

  public func load16Acquire(_ guest: UInt64) -> UInt16 { memory.load16Acquire(guest) }
  public func store16Release(_ guest: UInt64, _ value: UInt16) {
    memory.store16Release(guest, value)
  }
  public func read(_ guest: UInt64, count: Int) -> [UInt8] { memory.read(guest, count: count) }
  public func store32(_ guest: UInt64, _ value: UInt32) { memory.store32(guest, value) }
  public func beforeNotificationCheck() { memory.beforeNotificationCheck() }

  public func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    operations.pinQueue(queue, layout)
  }
  public func reset() -> Bool { operations.resetQueues() }
  public func setBusMaster(_ enabled: Bool) -> Bool { operations.setBusMaster(enabled) }
  public func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    for span in spans where span.length != 0 {
      guard operations.validatePayload(span) else { return .invalid }
    }
    return body()
  }
  public func readByte(_ address: UInt64) -> UInt8 { operations.readByte(address) }
  public func writeByte(_ address: UInt64, _ value: UInt8) {
    operations.writeByte(address, value)
  }
  public func inject(message: UInt64, data: UInt32) -> Bool {
    operations.injectInterrupt(message, data)
  }
  public func setINTx(asserted: Bool) { operations.setInterruptLine(asserted) }
}
