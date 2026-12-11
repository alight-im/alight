/// virtio socket device constants (virtio 1.3 section 5.10).
public enum VirtioVsockFeature {
  public static let stream: UInt64 = 1 << 0
  public static let seqpacket: UInt64 = 1 << 1
  public static let noImpliedStream: UInt64 = 1 << 2
}

public enum VirtioVsockType {
  public static let stream: UInt16 = 1
  public static let seqpacket: UInt16 = 2
}

public enum VirtioVsockOp {
  public static let invalid: UInt16 = 0
  public static let request: UInt16 = 1
  public static let response: UInt16 = 2
  public static let rst: UInt16 = 3
  public static let shutdown: UInt16 = 4
  public static let rw: UInt16 = 5
  public static let creditUpdate: UInt16 = 6
  public static let creditRequest: UInt16 = 7
}

public enum VirtioVsockShutdownFlag {
  public static let receive: UInt32 = 1 << 0
  public static let send: UInt32 = 1 << 1
}

public enum VirtioVsockSeqpacketFlag {
  public static let eom: UInt32 = 1 << 0
  public static let eor: UInt32 = 1 << 1
}

public enum VirtioVsockEvent {
  public static let transportReset: UInt32 = 0
}

/// One validated vsock packet exactly as virtio frames it: the 44-byte
/// header fields and the payload bytes named by the header's `length`.
/// Buffer capacity beyond `length` is not payload (virtio 1.3 §5.10.6).
public struct VirtioVsockPacket: Equatable, Sendable {
  public var sourceCID: UInt64
  public var destinationCID: UInt64
  public var sourcePort: UInt32
  public var destinationPort: UInt32
  public var length: UInt32
  public var type: UInt16
  public var op: UInt16
  public var flags: UInt32
  public var bufferAllocation: UInt32
  public var forwardCount: UInt32
  public var payload: [UInt8]

  public static let headerByteCount = 44

  public init(
    sourceCID: UInt64, destinationCID: UInt64, sourcePort: UInt32,
    destinationPort: UInt32, type: UInt16, op: UInt16, flags: UInt32 = 0,
    bufferAllocation: UInt32 = 0, forwardCount: UInt32 = 0, payload: [UInt8] = []
  ) {
    self.sourceCID = sourceCID
    self.destinationCID = destinationCID
    self.sourcePort = sourcePort
    self.destinationPort = destinationPort
    self.length = UInt32(payload.count)
    self.type = type
    self.op = op
    self.flags = flags
    self.bufferAllocation = bufferAllocation
    self.forwardCount = forwardCount
    self.payload = payload
  }

  public init?(headerBytes bytes: [UInt8], payload: [UInt8]) {
    guard bytes.count >= VirtioVsockPacket.headerByteCount else { return nil }
    let s = bytes[...]
    sourceCID = le64(s[0..<8])
    destinationCID = le64(s[8..<16])
    sourcePort = le32(s[16..<20])
    destinationPort = le32(s[20..<24])
    length = le32(s[24..<28])
    type = le16(s[28..<30])
    op = le16(s[30..<32])
    flags = le32(s[32..<36])
    bufferAllocation = le32(s[36..<40])
    forwardCount = le32(s[40..<44])
    self.payload = payload
  }

  public var headerBytes: [UInt8] {
    bytesLE64(sourceCID) + bytesLE64(destinationCID) + bytesLE32(sourcePort)
      + bytesLE32(destinationPort) + bytesLE32(length) + bytesLE16(type)
      + bytesLE16(op) + bytesLE32(flags) + bytesLE32(bufferAllocation)
      + bytesLE32(forwardCount)
  }

  public var serialized: [UInt8] { headerBytes + payload }

  /// The address tuple of a flow, symmetric in the two directions.
  public var flowKey: VirtioVsockFlowKey {
    VirtioVsockFlowKey(
      sourceCID: sourceCID, sourcePort: sourcePort,
      destinationCID: destinationCID, destinationPort: destinationPort)
  }
}

public struct VirtioVsockFlowKey: Equatable, Hashable, Sendable {
  public let sourceCID: UInt64
  public let sourcePort: UInt32
  public let destinationCID: UInt64
  public let destinationPort: UInt32

  public init(sourceCID: UInt64, sourcePort: UInt32, destinationCID: UInt64, destinationPort: UInt32) {
    self.sourceCID = sourceCID
    self.sourcePort = sourcePort
    self.destinationCID = destinationCID
    self.destinationPort = destinationPort
  }

  public var reversed: VirtioVsockFlowKey {
    VirtioVsockFlowKey(
      sourceCID: destinationCID, sourcePort: destinationPort,
      destinationCID: sourceCID, destinationPort: sourcePort)
  }
}

public enum VirtioVsockError: Error, Equatable, Sendable {
  case transmitContainsWritableBuffer
  case receiveContainsReadableBuffer
  case eventContainsReadableBuffer
  case transmitPacketTruncatedHeader
  case transmitPacketLengthOverflow
  case transmitSourceCIDInvalid
  case transmitDestinationCIDInvalid
  case transmitTypeNotNegotiated
  case transmitOperationInvalid
  case transmitOperationShapeInvalid
  case reservedCIDUsedForGuest
  case lengthDoesNotFitHost
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// The transmit ownership answer of the connection backend. `.completed`
/// means the complete packet changed ownership exactly once; `.wait` is
/// definite pre-transfer backpressure in which neither the packet nor its
/// descriptor chain changed ownership.
public enum VirtioVsockTransmitAnswer: Equatable, Sendable {
  case completed, wait
}

/// What one queue service call did. `.waiting` means a validated descriptor
/// head and its immutable packet snapshot are retained inside the device;
/// nothing was published and the next call retries it before younger work.
public enum VirtioVsockQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// The connection-oriented semantics behind the socket device. The device
/// model owns wire framing, endpoint and direction admission, the unknown-type
/// RST reply and the transport-reset event; the backend owns whether
/// connections exist, what they deliver and how much buffer space each side
/// publishes. This is the same split as the host socket layer in a VMM: the
/// virtqueues are the device, the byte streams behind them are not.
public protocol VirtioVsockBackend: Sendable {
  /// Accept one validated packet from the guest on the tx queue, or accept
  /// nothing. Replies the backend produces go back through
  /// `VirtioVsockDevice.enqueueForReceive`.
  func vsockDidReceiveFromGuest(_ packet: VirtioVsockPacket) -> VirtioVsockTransmitAnswer
}

/// The immutable backend operation of one validated transmit chain. The
/// packet bytes are copied before the first transfer attempt, so a retry
/// behind backpressure cannot be changed by later guest memory writes.
private enum VirtioVsockTransmitOperation: Equatable, Sendable {
  case forward(VirtioVsockPacket)
  case resetReply(VirtioVsockPacket)
}

/// One transmit head retained behind definite backpressure. The ring format
/// is part of the value so a split and a packed retry can never be confused.
private enum RetainedVsockTransmit: Equatable, Sendable {
  case split(chain: VirtioDescriptorChain, operation: VirtioVsockTransmitOperation)
  case packed(chain: PackedVirtqueueChain, operation: VirtioVsockTransmitOperation)
}

/// virtio-vsock device, device ID 19 (virtio 1.3 section 5.10). Three
/// virtqueues: rx, tx, event. The model implements the exact packet framing
/// and the device requirements of section 5.10.6: unknown packet types are
/// answered with RST, RW payloads are sized by the header length rather than
/// the buffer capacity, and receive packets are never fragmented across
/// partially consumed buffers.
///
/// Flow control deadlock avoidance (§5.10.6.1) is structural here: tx is
/// processed independently of rx availability, with rx-bound packets held in
/// bounded additional resources inside the device until the driver posts
/// buffers that fit them.
public struct VirtioVsockDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 19

  public private(set) var state: VirtioDeviceState
  public private(set) var receiveQueue: SplitVirtqueue
  public private(set) var transmitQueue: SplitVirtqueue
  public private(set) var eventQueue: SplitVirtqueue
  public private(set) var packedReceiveQueue: PackedVirtqueue
  public private(set) var packedTransmitQueue: PackedVirtqueue
  public private(set) var packedEventQueue: PackedVirtqueue
  public private(set) var guestCID: UInt64

  /// Rx-bound packets waiting for a buffer the driver has not posted yet.
  /// These are the specification's "additional resources outside the
  /// virtqueue"; the bound keeps one side from consuming unbounded memory
  /// in the other.
  private var pendingReceive: [VirtioVsockPacket]
  public let maximumPendingReceiveBytes: Int
  public private(set) var pendingReceiveBytes: Int

  /// Events waiting for an eventq buffer.
  private var pendingEvents: [UInt32]

  /// The transmit head retained behind definite backend or rx-resource
  /// backpressure. Reset is its cancellation point: `.wait` means ownership
  /// never moved to the backend, so forgetting it cannot drop committed work.
  private var retainedTransmit: RetainedVsockTransmit?

  public static func isReservedCID(_ cid: UInt64) -> Bool {
    cid == 0 || cid == 1 || cid == 2 || cid == 0xffff_ffff || cid == 0xffff_ffff_ffff_ffff
  }

  public init(
    guestCID: UInt64, maximumPendingReceiveBytes: Int = 1 << 20,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    precondition(!VirtioVsockDevice.isReservedCID(guestCID))
    precondition(guestCID <= 0xffff_ffff)
    let features = commonFeatures | VirtioVsockFeature.noImpliedStream
      | VirtioVsockFeature.stream | VirtioVsockFeature.seqpacket
    state = VirtioDeviceState(offeredFeatures: features)
    receiveQueue = SplitVirtqueue()
    transmitQueue = SplitVirtqueue()
    eventQueue = SplitVirtqueue()
    packedReceiveQueue = PackedVirtqueue()
    packedTransmitQueue = PackedVirtqueue()
    packedEventQueue = PackedVirtqueue()
    self.guestCID = guestCID
    pendingReceive = []
    self.maximumPendingReceiveBytes = maximumPendingReceiveBytes
    pendingReceiveBytes = 0
    pendingEvents = []
    retainedTransmit = nil
  }

  public mutating func reset() {
    state.reset()
    receiveQueue.reset()
    transmitQueue.reset()
    eventQueue.reset()
    packedReceiveQueue.reset()
    packedTransmitQueue.reset()
    packedEventQueue.reset()
    pendingReceive = []
    pendingReceiveBytes = 0
    pendingEvents = []
    retainedTransmit = nil
  }

  /// Reset the receive queue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The
  /// queue's available and used state returns to its default, including the
  /// broken state a protocol violation latched. Buffers are consumed and
  /// completed inside one service call, even when a packet does not fit, so
  /// no receive chain ownership crosses the reset point. Packets already
  /// accepted into the device's additional rx resources are device state,
  /// not ring state: they survive exactly as they survive the queue having
  /// no posted buffers and are placed into the buffers posted after
  /// re-enabling.
  public mutating func resetReceiveQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioVsockError.ringResetNotNegotiated
    }
    receiveQueue.reset()
    packedReceiveQueue.reset()
  }

  /// Reset the transmit queue under the same section 2.6.1 rules. A packet
  /// retained behind backend or rx-resource backpressure is dropped without
  /// completion exactly as device reset cancels it — `.wait` means neither
  /// the packet nor its descriptor chain changed ownership — while receive
  /// packets and events already accepted by the device, the guest CID and
  /// the feature negotiation are untouched.
  public mutating func resetTransmitQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioVsockError.ringResetNotNegotiated
    }
    transmitQueue.reset()
    packedTransmitQueue.reset()
    retainedTransmit = nil
  }

  /// Reset the event queue under the same section 2.6.1 rules. Event
  /// buffers are consumed and completed inside one service call, so only
  /// ring state and a broken latch return to the default. A pending
  /// transport-reset event is device state rather than ring state and is
  /// published into the buffers posted after re-enabling.
  public mutating func resetEventQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioVsockError.ringResetNotNegotiated
    }
    eventQueue.reset()
    packedEventQueue.reset()
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// Device configuration exactly as the transport exposes it.
  public var configurationBytes: [UInt8] { bytesLE64(guestCID) }

  /// Update the guest CID after a migration. This is the device side of the
  /// transport-reset contract: the configuration changes and the event is
  /// delivered on the event queue.
  public mutating func applyTransportReset(newGuestCID: UInt64) {
    precondition(!VirtioVsockDevice.isReservedCID(newGuestCID))
    guestCID = newGuestCID
    state.configurationChanged()
    pendingEvents.append(VirtioVsockEvent.transportReset)
  }

  /// Enqueue a device-initiated packet for the rx queue. The packet is held
  /// in additional resources when no rx buffer is posted or the posted
  /// buffer cannot hold it whole; the byte budget is the flow-control
  /// deadlock bound of §5.10.6.1. Returns false when the budget is
  /// exhausted, in which case the caller (the backend) must apply back
  /// pressure instead of the packet disappearing.
  @discardableResult
  public mutating func enqueueForReceive(_ packet: VirtioVsockPacket) -> Bool {
    let bytes = VirtioVsockPacket.headerByteCount + packet.payload.count
    guard pendingReceiveBytes + bytes <= maximumPendingReceiveBytes else { return false }
    pendingReceive.append(packet)
    pendingReceiveBytes += bytes
    return true
  }

  private static func brokenQueue(_ queue: SplitVirtqueue) -> SplitVirtqueue {
    SplitVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      nextUsedIndex: queue.nextUsedIndex, broken: true)
  }

  private static func brokenQueue(_ queue: PackedVirtqueue) -> PackedVirtqueue {
    PackedVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      availableWrapCounter: queue.availableWrapCounter, broken: true)
  }

  private static func validEndpointCID(_ cid: UInt64) -> Bool {
    cid == 2 || (cid >= 3 && cid < 0xffff_ffff)
  }

  /// virtio 1.3 made stream and seqpacket separate feature bits while keeping
  /// stream as the compatibility default when the old no-feature negotiation
  /// shape is used. This device offers the explicit bits; the implied forms
  /// below are the spec's compatibility forms rather than an extra profile.
  private static func typeAccepted(_ type: UInt16, acceptedFeatures: UInt64) -> Bool {
    if type == VirtioVsockType.seqpacket {
      return acceptedFeatures & VirtioVsockFeature.seqpacket != 0
    }
    guard type == VirtioVsockType.stream else { return false }
    let socketFeatures = VirtioVsockFeature.stream | VirtioVsockFeature.seqpacket
      | VirtioVsockFeature.noImpliedStream
    return acceptedFeatures & VirtioVsockFeature.stream != 0
      || acceptedFeatures & socketFeatures == 0
      || (acceptedFeatures & VirtioVsockFeature.seqpacket != 0
        && acceptedFeatures & VirtioVsockFeature.noImpliedStream == 0)
  }

  /// Validate every packet fact the device can judge without connection
  /// state. Connection credit, shutdown ordering and listener existence stay
  /// in the backend where the flow state lives. Unknown types are excluded
  /// here because §5.10.6.4.2 gives them a mandatory RST reply instead.
  private static func validateTransmitPacket(
    _ packet: VirtioVsockPacket, guestCID: UInt64, acceptedFeatures: UInt64
  ) throws {
    guard packet.sourceCID == guestCID else {
      throw VirtioVsockError.transmitSourceCIDInvalid
    }
    guard validEndpointCID(packet.destinationCID), packet.destinationCID != guestCID else {
      throw VirtioVsockError.transmitDestinationCIDInvalid
    }
    guard packet.type == VirtioVsockType.stream || packet.type == VirtioVsockType.seqpacket
    else { return }
    guard typeAccepted(packet.type, acceptedFeatures: acceptedFeatures) else {
      throw VirtioVsockError.transmitTypeNotNegotiated
    }
    guard (UInt16(1)...UInt16(7)).contains(packet.op) else {
      throw VirtioVsockError.transmitOperationInvalid
    }

    let validShape: Bool
    switch packet.op {
    case VirtioVsockOp.request, VirtioVsockOp.response, VirtioVsockOp.rst,
      VirtioVsockOp.creditUpdate, VirtioVsockOp.creditRequest:
      validShape = packet.payload.isEmpty && packet.flags == 0
    case VirtioVsockOp.shutdown:
      validShape = packet.payload.isEmpty && packet.flags != 0 && packet.flags <= 3
    case VirtioVsockOp.rw:
      validShape = packet.type == VirtioVsockType.stream
        ? packet.flags == 0
        : packet.flags <= (VirtioVsockSeqpacketFlag.eom | VirtioVsockSeqpacketFlag.eor)
    default:
      validShape = false
    }
    guard validShape else { throw VirtioVsockError.transmitOperationShapeInvalid }
  }

  /// Process one tx-queue buffer. The buffer chain is device-readable only;
  /// the first 44 readable bytes are the header, and exactly `length` bytes
  /// after it are payload regardless of further buffer capacity.
  ///
  /// A packet whose type is neither stream nor seqpacket is answered with RST
  /// on the rx path, per the device requirements of §5.10.6.4.2; it is not a
  /// queue-breaking error. Host `.wait` and an exhausted device-side reply
  /// budget both retain the validated head with an immutable operation
  /// snapshot: no packet changes ownership, no used element is published and
  /// no younger transmit buffer on this queue may pass it. Device reset is
  /// the cancellation point. A malformed chain or packet breaks the queue
  /// deterministically rather than being reinterpreted as later input.
  /// Decode and validate one gathered transmit chain body into its immutable
  /// backend operation, exactly as §5.10.6 requires: the first 44 bytes are
  /// the header, exactly `length` bytes after it are payload regardless of
  /// further capacity, and an unknown type becomes a mandatory RST reply
  /// mirrored back towards the source of the offending packet.
  private static func decodeTransmitOperation(
    bytes: [UInt8], guestCID: UInt64, acceptedFeatures: UInt64
  ) throws -> VirtioVsockTransmitOperation {
    let headerBytes = Array(bytes[0..<VirtioVsockPacket.headerByteCount])
    guard let probe = VirtioVsockPacket(headerBytes: headerBytes, payload: []) else {
      throw VirtioVsockError.transmitPacketTruncatedHeader
    }
    let payloadCount = Int(probe.length)
    guard UInt64(payloadCount) <= UInt64(bytes.count) - UInt64(VirtioVsockPacket.headerByteCount)
    else { throw VirtioVsockError.transmitPacketLengthOverflow }
    let payload = Array(
      bytes[VirtioVsockPacket.headerByteCount..<(VirtioVsockPacket.headerByteCount + payloadCount)])
    guard let packet = VirtioVsockPacket(headerBytes: headerBytes, payload: payload) else {
      throw VirtioVsockError.transmitPacketTruncatedHeader
    }
    try validateTransmitPacket(
      packet, guestCID: guestCID, acceptedFeatures: acceptedFeatures)

    if packet.type != VirtioVsockType.stream && packet.type != VirtioVsockType.seqpacket {
      return .resetReply(
        VirtioVsockPacket(
          sourceCID: packet.destinationCID, destinationCID: packet.sourceCID,
          sourcePort: packet.destinationPort, destinationPort: packet.sourcePort,
          type: packet.type, op: VirtioVsockOp.rst))
    }
    return .forward(packet)
  }

  private static func validateTransmitShape(readableBytes: UInt64, writableBytes: UInt64) throws {
    guard writableBytes == 0 else {
      throw VirtioVsockError.transmitContainsWritableBuffer
    }
    guard readableBytes >= UInt64(VirtioVsockPacket.headerByteCount) else {
      throw VirtioVsockError.transmitPacketTruncatedHeader
    }
  }

  /// Service the backend operation of one retained or freshly decoded
  /// transmit head. True means ownership moved and the chain may complete;
  /// false means definite backpressure retained the operation unchanged.
  private mutating func serveTransmitOperation(
    _ operation: VirtioVsockTransmitOperation, backend: any VirtioVsockBackend
  ) -> Bool {
    switch operation {
    case .forward(let packet):
      switch backend.vsockDidReceiveFromGuest(packet) {
      case .wait: return false
      case .completed: return true
      }
    case .resetReply(let packet):
      return enqueueForReceive(packet)
    }
  }

  @discardableResult
  public mutating func processTransmitOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioVsockBackend
  ) throws -> VirtioVsockQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioVsockError.ringModeNotNegotiated
    }
    do {
      let chain: VirtioDescriptorChain
      let operation: VirtioVsockTransmitOperation
      if case .split(let retainedChain, let retainedOperation)? = retainedTransmit {
        chain = retainedChain
        operation = retainedOperation
      } else if retainedTransmit != nil {
        throw VirtioVsockError.ringModeNotNegotiated
      } else {
        guard let popped = try transmitQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        try Self.validateTransmitShape(
          readableBytes: popped.readableBytes, writableBytes: popped.writableBytes)
        chain = popped
        operation = try Self.decodeTransmitOperation(
          bytes: try gatherReadableBytes(popped, memory: memory),
          guestCID: guestCID, acceptedFeatures: state.acceptedFeatures)
      }
      let request: RetainedVsockTransmit = .split(chain: chain, operation: operation)

      guard serveTransmitOperation(operation, backend: backend) else {
        retainedTransmit = request
        return .waiting
      }

      // TX buffers complete with used length zero: nothing is written. Once
      // ownership moved, completion failure cannot be retried as a transmit.
      retainedTransmit = nil
      let interrupt = try transmitQueue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    } catch {
      retainedTransmit = nil
      if !transmitQueue.broken { transmitQueue = Self.brokenQueue(transmitQueue) }
      throw error
    }
  }

  /// Process one tx-queue buffer list of a packed ring selected by feature
  /// negotiation. The exact packet framing, RST reply, ownership boundaries
  /// and backpressure retention are the split-ring behavior; only
  /// availability detection, list metadata and the one used descriptor's
  /// placement are packed-ring operations.
  @discardableResult
  public mutating func processTransmitOnePacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioVsockBackend
  ) throws -> VirtioVsockQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioVsockError.ringModeNotNegotiated
    }
    do {
      let chain: PackedVirtqueueChain
      let operation: VirtioVsockTransmitOperation
      if case .packed(let retainedChain, let retainedOperation)? = retainedTransmit {
        chain = retainedChain
        operation = retainedOperation
      } else if retainedTransmit != nil {
        throw VirtioVsockError.ringModeNotNegotiated
      } else {
        guard let popped = try packedTransmitQueue.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        try Self.validateTransmitShape(
          readableBytes: popped.readableBytes, writableBytes: popped.writableBytes)
        chain = popped
        operation = try Self.decodeTransmitOperation(
          bytes: try gatherReadableBytes(popped, memory: memory),
          guestCID: guestCID, acceptedFeatures: state.acceptedFeatures)
      }
      let request: RetainedVsockTransmit = .packed(chain: chain, operation: operation)

      guard serveTransmitOperation(operation, backend: backend) else {
        retainedTransmit = request
        return .waiting
      }

      retainedTransmit = nil
      let interrupt = try packedTransmitQueue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    } catch {
      retainedTransmit = nil
      if !packedTransmitQueue.broken { packedTransmitQueue = Self.brokenQueue(packedTransmitQueue) }
      throw error
    }
  }

  /// Fill rx buffers with pending device-initiated packets, one whole
  /// packet per buffer chain. A packet smaller than the buffer leaves the
  /// rest of the buffer unused: the used length names exactly header plus
  /// payload. A packet larger than the buffer waits; packets are never
  /// fragmented across chains, so the driver-visible record boundary of
  /// seqpacket semantics is preserved for both types.
  @discardableResult
  public mutating func processReceiveOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioVsockError.ringModeNotNegotiated
    }
    do {
      guard !pendingReceive.isEmpty else { return nil }
      guard let chain = try receiveQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }

      guard chain.readableBytes == 0 else {
        throw VirtioVsockError.receiveContainsReadableBuffer
      }
      let packet = pendingReceive[0]
      let serialized = packet.serialized
      guard chain.writableBytes >= UInt64(serialized.count) else {
        // The chain was popped and must be completed, but the packet does
        // not fit. Complete the buffer empty (used length zero) so the
        // driver can post a larger one; the packet stays pending.
        return try receiveQueue.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
      }
      try scatterWritableBytes(serialized, into: chain, memory: memory)
      pendingReceive.removeFirst()
      pendingReceiveBytes -= serialized.count
      return try receiveQueue.complete(
        chain, bytesWritten: UInt64(serialized.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
    } catch {
      if !receiveQueue.broken { receiveQueue = Self.brokenQueue(receiveQueue) }
      throw error
    }
  }

  /// Fill rx buffer lists of a packed ring selected by feature negotiation,
  /// one whole packet per list. The exact fit rules, empty-completion
  /// reposting behavior and whole-packet record boundaries are the
  /// split-ring behavior; only availability detection, list metadata and
  /// the one used descriptor's placement are packed-ring operations.
  @discardableResult
  public mutating func processReceiveOnePacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioVsockError.ringModeNotNegotiated
    }
    do {
      guard !pendingReceive.isEmpty else { return nil }
      guard let chain = try packedReceiveQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }

      guard chain.readableBytes == 0 else {
        throw VirtioVsockError.receiveContainsReadableBuffer
      }
      let packet = pendingReceive[0]
      let serialized = packet.serialized
      guard chain.writableBytes >= UInt64(serialized.count) else {
        return try packedReceiveQueue.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
      }
      try scatterWritableBytes(serialized, into: chain, memory: memory)
      pendingReceive.removeFirst()
      pendingReceiveBytes -= serialized.count
      return try packedReceiveQueue.complete(
        chain, bytesWritten: UInt64(serialized.count), layout: layout,
        memory: memory, features: state.acceptedFeatures)
    } catch {
      if !packedReceiveQueue.broken { packedReceiveQueue = Self.brokenQueue(packedReceiveQueue) }
      throw error
    }
  }

  /// Fill one eventq buffer with a pending event. Event buffers are
  /// device-writable only and exactly the 4-byte event structure is
  /// published as the used length.
  @discardableResult
  public mutating func processEventOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioVsockError.ringModeNotNegotiated
    }
    do {
      guard !pendingEvents.isEmpty else { return nil }
      guard let chain = try eventQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }

      guard chain.readableBytes == 0 else {
        throw VirtioVsockError.eventContainsReadableBuffer
      }
      let event = pendingEvents[0]
      let bytes = bytesLE32(event)
      guard chain.writableBytes >= 4 else {
        return try eventQueue.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
      }
      try scatterWritableBytes(bytes, into: chain, memory: memory)
      pendingEvents.removeFirst()
      return try eventQueue.complete(
        chain, bytesWritten: 4, layout: layout, memory: memory,
        features: state.acceptedFeatures)
    } catch {
      if !eventQueue.broken { eventQueue = Self.brokenQueue(eventQueue) }
      throw error
    }
  }

  public var hasPendingTransmitWork: Bool { retainedTransmit != nil }
  public var hasPendingReceiveWork: Bool { !pendingReceive.isEmpty }
  public var hasPendingEventWork: Bool { !pendingEvents.isEmpty }

  /// Fill one eventq buffer list of a packed ring selected by feature
  /// negotiation. The exact 4-byte event publication and undersized-buffer
  /// empty completion are the split-ring behavior; only availability
  /// detection and the one used descriptor's placement are packed-ring
  /// operations.
  @discardableResult
  public mutating func processEventOnePacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioVsockError.ringModeNotNegotiated
    }
    do {
      guard !pendingEvents.isEmpty else { return nil }
      guard let chain = try packedEventQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }

      guard chain.readableBytes == 0 else {
        throw VirtioVsockError.eventContainsReadableBuffer
      }
      let event = pendingEvents[0]
      let bytes = bytesLE32(event)
      guard chain.writableBytes >= 4 else {
        return try packedEventQueue.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
      }
      try scatterWritableBytes(bytes, into: chain, memory: memory)
      pendingEvents.removeFirst()
      return try packedEventQueue.complete(
        chain, bytesWritten: 4, layout: layout, memory: memory,
        features: state.acceptedFeatures)
    } catch {
      if !packedEventQueue.broken { packedEventQueue = Self.brokenQueue(packedEventQueue) }
      throw error
    }
  }

  /// Credit accounting helper implementing §5.10.6.3 exactly: the free
  /// receive buffer space a sender may use for one flow.
  public static func peerFreeBufferSpace(
    peerBufferAllocation: UInt32, transmitCount: UInt32, peerForwardCount: UInt32
  ) -> UInt32 {
    peerBufferAllocation &- (transmitCount &- peerForwardCount)
  }
}
