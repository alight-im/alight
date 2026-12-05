/// virtio-console feature bits (virtio 1.3 section 5.3.3).
public enum VirtioConsoleFeature {
  public static let size: UInt64 = 1 << 0
  public static let multiport: UInt64 = 1 << 1
  public static let emergencyWrite: UInt64 = 1 << 2
}

public enum VirtioConsoleControlEvent: UInt16, Equatable, Sendable {
  case deviceReady = 0
  case deviceAdd = 1
  case deviceRemove = 2
  case portReady = 3
  case consolePort = 4
  case resize = 5
  case portOpen = 6
  case portName = 7
}

public struct VirtioConsoleControlMessage: Equatable, Sendable {
  public let port: UInt32
  public let event: UInt16
  public let value: UInt16
  public let payload: [UInt8]

  public init(port: UInt32, event: UInt16, value: UInt16, payload: [UInt8] = []) {
    self.port = port
    self.event = event
    self.value = value
    self.payload = payload
  }

  public var encoded: [UInt8] {
    bytesLE32(port) + bytesLE16(event) + bytesLE16(value) + payload
  }

  public init?(bytes: [UInt8]) {
    guard bytes.count >= 8 else { return nil }
    port = le32(bytes[0..<4])
    event = le16(bytes[4..<6])
    value = le16(bytes[6..<8])
    payload = Array(bytes.dropFirst(8))
  }
}

public struct VirtioConsolePortState: Equatable, Sendable {
  public var exists: Bool
  public var driverReady: Bool
  public var hostOpen: Bool
  public var guestOpen: Bool
  public var isConsole: Bool
  public var name: [UInt8]

  public init(exists: Bool = false) {
    self.exists = exists
    driverReady = false
    hostOpen = false
    guestOpen = false
    isConsole = false
    name = []
  }
}

/// Host end of a console port. The port directions are named from the
/// device's point of view: bytes the guest transmits arrive in
/// `acceptConsolePortBytes`; bytes the host supplies with `enqueueInput` are
/// placed into the guest's receiveq.
///
/// Console output has no wire error or partial-credit answer. Acceptance is
/// therefore atomic: true means the complete byte run was consumed exactly
/// once, false means none of it was and the device retains the queue chain
/// with an immutable snapshot of its bytes. A host whose sink is permanently
/// gone chooses its own drop policy by accepting the bytes itself; the device
/// never guesses that output is disposable.
public protocol VirtioConsoleBackend: Sendable {
  func acceptConsolePortBytes(_ port: UInt32, bytes: [UInt8]) -> Bool
  func emergencyConsoleWrite(_ byte: UInt8)
  func consoleDeviceReady(success: Bool)
  func consolePortReady(_ port: UInt32, success: Bool)
  func consolePortOpenChanged(_ port: UInt32, open: Bool)
}

extension VirtioConsoleBackend {
  public func emergencyConsoleWrite(_ byte: UInt8) {}
  public func consoleDeviceReady(success: Bool) {}
  public func consolePortReady(_ port: UInt32, success: Bool) {}
  public func consolePortOpenChanged(_ port: UInt32, open: Bool) {}
}

/// What one data-queue service call did. `.waiting` means a transmit chain
/// head and its immutable byte snapshot are retained inside the device behind
/// definite host backpressure and nothing was published; the next call
/// retries them before consuming younger work on that port.
public enum VirtioConsoleQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

public enum VirtioConsoleDeviceError: Error, Equatable, Sendable {
  case invalidPort
  case portAlreadyExists
  case portDoesNotExist
  case portBusy
  case transmitContainsWritableBuffer
  case receiveContainsReadableBuffer
  case receiveHasNoCapacity
  case controlTransmitContainsWritableBuffer
  case controlMessageMalformed
  case controlMessageFromWrongDirection
  case controlBufferTooSmall
  case lengthDoesNotFitHost
}

/// virtio-console device ID 3, including port-zero data queues, multiport
/// control messages, console resize notifications and emergency write. The
/// model deliberately treats control messages as indivisible used buffers:
/// PORT_NAME and RESIZE have no length field, so splitting one across used
/// buffers would make the wire format ambiguous.
public struct VirtioConsoleDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 3

  public private(set) var state: VirtioDeviceState
  public private(set) var receiveQueues: [SplitVirtqueue]
  public private(set) var transmitQueues: [SplitVirtqueue]
  public private(set) var controlReceiveQueue: SplitVirtqueue
  public private(set) var controlTransmitQueue: SplitVirtqueue
  public private(set) var ports: [VirtioConsolePortState]
  public private(set) var columns: UInt16
  public private(set) var rows: UInt16
  public let maximumPortCount: UInt32
  /// Embedder policy bounds of the host-input byte buffer behind each port
  /// and of device-to-driver control records awaiting queue capacity. The
  /// wire has no lossy drop semantic for either, so overflow is definite
  /// backpressure to the embedder rather than silent loss.
  public let maximumBufferedInputBytes: Int
  public let maximumBufferedControlMessages: Int
  private let initialColumns: UInt16
  private let initialRows: UInt16

  private var pendingInput: [[UInt8]]
  private var retainedTransmit: [RetainedConsoleTransmit?]
  private var controlMessagesToDriver: [VirtioConsoleControlMessage]

  /// One device-owned transmit attempt. The descriptor chain is already
  /// immutable; copying its byte payload before the first host attempt keeps
  /// later guest writes from rewriting work that definite backpressure has
  /// kept inside the device.
  private struct RetainedConsoleTransmit: Equatable, Sendable {
    var chain: VirtioDescriptorChain
    var bytes: [UInt8]
  }

  public init(
    maximumPortCount: UInt32 = 1,
    columns: UInt16 = 80,
    rows: UInt16 = 25,
    emergencyWrite: Bool = true,
    maximumBufferedInputBytes: Int = 65_536,
    maximumBufferedControlMessages: Int = 256,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    precondition(maximumPortCount >= 1)
    precondition(maximumBufferedInputBytes > 0 && maximumBufferedControlMessages > 0)
    var features = commonFeatures | VirtioConsoleFeature.size
    if maximumPortCount > 1 { features |= VirtioConsoleFeature.multiport }
    if emergencyWrite { features |= VirtioConsoleFeature.emergencyWrite }
    state = VirtioDeviceState(offeredFeatures: features)
    let count = Int(maximumPortCount)
    receiveQueues = [SplitVirtqueue](repeating: SplitVirtqueue(), count: count)
    transmitQueues = [SplitVirtqueue](repeating: SplitVirtqueue(), count: count)
    controlReceiveQueue = SplitVirtqueue()
    controlTransmitQueue = SplitVirtqueue()
    ports = [VirtioConsolePortState](repeating: VirtioConsolePortState(), count: count)
    ports[0].exists = true
    ports[0].isConsole = true
    self.columns = columns
    self.rows = rows
    initialColumns = columns
    initialRows = rows
    self.maximumPortCount = maximumPortCount
    self.maximumBufferedInputBytes = maximumBufferedInputBytes
    self.maximumBufferedControlMessages = maximumBufferedControlMessages
    pendingInput = [[UInt8]](repeating: [], count: count)
    retainedTransmit = [RetainedConsoleTransmit?](repeating: nil, count: count)
    controlMessagesToDriver = []
  }

  public mutating func reset() {
    state.reset()
    for index in receiveQueues.indices { receiveQueues[index].reset() }
    for index in transmitQueues.indices { transmitQueues[index].reset() }
    controlReceiveQueue.reset()
    controlTransmitQueue.reset()
    for index in ports.indices {
      let exists = index == 0
      ports[index] = VirtioConsolePortState(exists: exists)
      if exists { ports[index].isConsole = true }
    }
    columns = initialColumns
    rows = initialRows
    for index in pendingInput.indices { pendingInput[index] = [] }
    for index in retainedTransmit.indices { retainedTransmit[index] = nil }
    controlMessagesToDriver = []
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  public func configurationBytes() -> [UInt8] {
    bytesLE16(columns) + bytesLE16(rows) + bytesLE32(maximumPortCount) + bytesLE32(0)
  }

  /// The emergency-write field is write-only in practice. Any configuration
  /// write covering its low byte emits that byte immediately, even before the
  /// driver acknowledges the device, as virtio requires.
  public func writeConfiguration(
    at offset: Int, bytes: [UInt8], backend: any VirtioConsoleBackend
  ) {
    guard state.offeredFeatures & VirtioConsoleFeature.emergencyWrite != 0,
      offset <= 8, offset + bytes.count > 8, bytes.count > 0
    else { return }
    backend.emergencyConsoleWrite(bytes[8 - offset])
  }

  private func validPort(_ port: UInt32) -> Bool {
    port < maximumPortCount
  }

  /// Add a port and announce it to the driver. Port zero exists at reset and
  /// cannot be hot-added. False is control-event backpressure: neither the
  /// port state nor the event stream changed.
  @discardableResult
  public mutating func addPort(_ port: UInt32) throws -> Bool {
    guard validPort(port), port != 0 else { throw VirtioConsoleDeviceError.invalidPort }
    guard !ports[Int(port)].exists else { throw VirtioConsoleDeviceError.portAlreadyExists }
    guard controlMessagesToDriver.count < maximumBufferedControlMessages else { return false }
    ports[Int(port)].exists = true
    controlMessagesToDriver.append(
      VirtioConsoleControlMessage(
        port: port, event: VirtioConsoleControlEvent.deviceAdd.rawValue, value: 0))
    return true
  }

  @discardableResult
  public mutating func removePort(_ port: UInt32) throws -> Bool {
    guard validPort(port), port != 0 else { throw VirtioConsoleDeviceError.invalidPort }
    guard ports[Int(port)].exists else { throw VirtioConsoleDeviceError.portDoesNotExist }
    // A retained transmit chain is device-owned output. Removal cannot
    // complete it (the data path needs the port's queue layout and memory),
    // so the port stays present until host backpressure or a device reset
    // resolves that ownership.
    guard retainedTransmit[Int(port)] == nil else { throw VirtioConsoleDeviceError.portBusy }
    guard controlMessagesToDriver.count < maximumBufferedControlMessages else { return false }
    ports[Int(port)] = VirtioConsolePortState()
    pendingInput[Int(port)] = []
    controlMessagesToDriver.append(
      VirtioConsoleControlMessage(
        port: port, event: VirtioConsoleControlEvent.deviceRemove.rawValue, value: 0))
    return true
  }

  @discardableResult
  public mutating func namePort(_ port: UInt32, utf8Name: [UInt8]) throws -> Bool {
    guard validPort(port), ports[Int(port)].exists else {
      throw VirtioConsoleDeviceError.portDoesNotExist
    }
    guard controlMessagesToDriver.count < maximumBufferedControlMessages else { return false }
    ports[Int(port)].name = utf8Name
    controlMessagesToDriver.append(
      VirtioConsoleControlMessage(
        port: port, event: VirtioConsoleControlEvent.portName.rawValue,
        value: 0, payload: utf8Name))
    return true
  }

  @discardableResult
  public mutating func markConsolePort(_ port: UInt32) throws -> Bool {
    guard validPort(port), ports[Int(port)].exists else {
      throw VirtioConsoleDeviceError.portDoesNotExist
    }
    guard controlMessagesToDriver.count < maximumBufferedControlMessages else { return false }
    ports[Int(port)].isConsole = true
    controlMessagesToDriver.append(
      VirtioConsoleControlMessage(
        port: port, event: VirtioConsoleControlEvent.consolePort.rawValue, value: 0))
    return true
  }

  @discardableResult
  public mutating func resizePort(_ port: UInt32, columns: UInt16, rows: UInt16) throws -> Bool {
    guard validPort(port), ports[Int(port)].exists else {
      throw VirtioConsoleDeviceError.portDoesNotExist
    }
    guard controlMessagesToDriver.count < maximumBufferedControlMessages else { return false }
    if port == 0 {
      self.columns = columns
      self.rows = rows
      state.configurationChanged()
    }
    controlMessagesToDriver.append(
      VirtioConsoleControlMessage(
        port: port, event: VirtioConsoleControlEvent.resize.rawValue,
        value: 0, payload: bytesLE16(columns) + bytesLE16(rows)))
    return true
  }

  @discardableResult
  public mutating func setHostPortOpen(_ port: UInt32, open: Bool) throws -> Bool {
    guard validPort(port), ports[Int(port)].exists else {
      throw VirtioConsoleDeviceError.portDoesNotExist
    }
    guard controlMessagesToDriver.count < maximumBufferedControlMessages else { return false }
    ports[Int(port)].hostOpen = open
    controlMessagesToDriver.append(
      VirtioConsoleControlMessage(
        port: port, event: VirtioConsoleControlEvent.portOpen.rawValue,
        value: open ? 1 : 0))
    return true
  }

  public var hasControlMessageForDriver: Bool { !controlMessagesToDriver.isEmpty }

  /// Queue host input for a port. Bytes are consumed by receiveq processing;
  /// a buffer larger than the available input is filled only with the input's
  /// exact length and completed. The input byte buffer is finite device
  /// memory: false means none of `bytes` was accepted, so the embedder keeps
  /// the whole run rather than the device inventing a partial byte-stream
  /// boundary.
  @discardableResult
  public mutating func enqueueInput(port: UInt32, bytes: [UInt8]) throws -> Bool {
    guard validPort(port), ports[Int(port)].exists else {
      throw VirtioConsoleDeviceError.portDoesNotExist
    }
    let index = Int(port)
    guard bytes.count <= maximumBufferedInputBytes - pendingInput[index].count else {
      return false
    }
    pendingInput[index] += bytes
    return true
  }

  /// Service one guest-to-host data buffer. Used length is zero because the
  /// device writes nothing into transmitq descriptors. Host backpressure
  /// retains the chain head and its immutable byte snapshot inside the
  /// device; no byte changes ownership and no younger transmit buffer on the
  /// port may pass it.
  @discardableResult
  public mutating func processTransmit(
    port: UInt32, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioConsoleBackend
  ) throws -> VirtioConsoleQueueResult {
    guard validPort(port), ports[Int(port)].exists else {
      throw VirtioConsoleDeviceError.portDoesNotExist
    }
    let index = Int(port)
    let request: RetainedConsoleTransmit
    if let retained = retainedTransmit[index] {
      request = retained
    } else {
      guard let chain = try transmitQueues[index].pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      guard chain.writableBytes == 0 else {
        throw VirtioConsoleDeviceError.transmitContainsWritableBuffer
      }
      request = RetainedConsoleTransmit(
        chain: chain, bytes: try gatherReadableBytes(chain, memory: memory))
    }
    guard backend.acceptConsolePortBytes(port, bytes: request.bytes) else {
      retainedTransmit[index] = request
      return .waiting
    }
    retainedTransmit[index] = nil
    let interrupt = try transmitQueues[index].complete(
      request.chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }

  private func scatterConsoleBytes(
    _ bytes: [UInt8], into chain: VirtioDescriptorChain, memory: any VirtioMemory
  ) throws {
    var offset = 0
    for segment in chain.segments where segment.writable {
      guard segment.length <= UInt64(Int.max) else {
        throw VirtioConsoleDeviceError.lengthDoesNotFitHost
      }
      let count = min(Int(segment.length), bytes.count - offset)
      if count == 0 { return }
      try memory.writeBytes(
        at: segment.address, bytes: Array(bytes[offset..<(offset + count)]))
      offset += count
      if offset == bytes.count { return }
    }
  }

  /// Service one receiveq buffer if host input is waiting. When no input is
  /// waiting the available buffer is deliberately left in the ring rather
  /// than being consumed as a zero-length read.
  @discardableResult
  public mutating func processReceive(
    port: UInt32, layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard validPort(port), ports[Int(port)].exists else {
      throw VirtioConsoleDeviceError.portDoesNotExist
    }
    let index = Int(port)
    guard !pendingInput[index].isEmpty else { return nil }
    guard let chain = try receiveQueues[index].pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes == 0 else {
      throw VirtioConsoleDeviceError.receiveContainsReadableBuffer
    }
    guard chain.writableBytes != 0 else {
      throw VirtioConsoleDeviceError.receiveHasNoCapacity
    }
    let count64 = min(chain.writableBytes, UInt64(pendingInput[index].count))
    guard count64 <= UInt64(Int.max) else { throw VirtioConsoleDeviceError.lengthDoesNotFitHost }
    let count = Int(count64)
    let bytes = Array(pendingInput[index].prefix(count))
    try scatterConsoleBytes(bytes, into: chain, memory: memory)
    let interrupt = try receiveQueues[index].complete(
      chain, bytesWritten: UInt64(count), layout: layout, memory: memory,
      features: state.acceptedFeatures)
    // Host input leaves the device only after the used record that hands it
    // to the driver exists. Before then the bytes are still device-owned;
    // whatever an interrupted scatter put in an unpublished buffer is not
    // observable input.
    pendingInput[index].removeFirst(count)
    return interrupt
  }

  /// Put one pending device-to-driver control message into the control
  /// receiveq. The message is never split; a short driver buffer is a
  /// device-visible protocol error rather than a truncated message.
  @discardableResult
  public mutating func processControlReceive(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioConsoleFeature.multiport != 0,
      !controlMessagesToDriver.isEmpty
    else { return nil }
    guard let chain = try controlReceiveQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes == 0 else {
      throw VirtioConsoleDeviceError.receiveContainsReadableBuffer
    }
    guard let message = controlMessagesToDriver.first else { return nil }
    let encoded = message.encoded
    guard UInt64(encoded.count) <= chain.writableBytes else {
      throw VirtioConsoleDeviceError.controlBufferTooSmall
    }
    try scatterConsoleBytes(encoded, into: chain, memory: memory)
    let interrupt = try controlReceiveQueue.complete(
      chain, bytesWritten: UInt64(encoded.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
    // Same ownership rule as port input: the control record is removed only
    // after its used entry has been published.
    controlMessagesToDriver.removeFirst()
    return interrupt
  }

  /// Consume one driver-to-device control message. Unknown device-only event
  /// numbers are protocol violations and are surfaced rather than being
  /// silently ignored as host input.
  @discardableResult
  public mutating func processControlTransmit(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioConsoleBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioConsoleFeature.multiport != 0 else { return nil }
    guard let chain = try controlTransmitQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.writableBytes == 0 else {
      throw VirtioConsoleDeviceError.controlTransmitContainsWritableBuffer
    }
    let bytes = try gatherReadableBytes(chain, memory: memory)
    guard let message = VirtioConsoleControlMessage(bytes: bytes) else {
      throw VirtioConsoleDeviceError.controlMessageMalformed
    }
    guard let event = VirtioConsoleControlEvent(rawValue: message.event) else {
      throw VirtioConsoleDeviceError.controlMessageMalformed
    }
    switch event {
    case .deviceReady:
      backend.consoleDeviceReady(success: message.value == 1)
    case .portReady:
      guard validPort(message.port), ports[Int(message.port)].exists else {
        throw VirtioConsoleDeviceError.portDoesNotExist
      }
      ports[Int(message.port)].driverReady = message.value == 1
      backend.consolePortReady(message.port, success: message.value == 1)
    case .portOpen:
      guard validPort(message.port), ports[Int(message.port)].exists else {
        throw VirtioConsoleDeviceError.portDoesNotExist
      }
      guard message.value <= 1 else { throw VirtioConsoleDeviceError.controlMessageMalformed }
      ports[Int(message.port)].guestOpen = message.value == 1
      backend.consolePortOpenChanged(message.port, open: message.value == 1)
    case .deviceAdd, .deviceRemove, .consolePort, .resize, .portName:
      throw VirtioConsoleDeviceError.controlMessageFromWrongDirection
    }
    return try controlTransmitQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }
}
