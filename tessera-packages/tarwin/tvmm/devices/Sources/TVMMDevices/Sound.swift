/// virtio sound device model (virtio 1.3 section 5.14), device ID 25. The
/// reference profile is message-based PCM only: mono/stereo interleaved S16
/// samples at 48 kHz over the transmit and receive queues, with zero jacks,
/// zero channel maps and no control elements, shared-memory transport,
/// polling suppression or event generation. Stream lifecycle transitions
/// commit only after the backend's host audio-service transition commits.
///
/// Host starvation is exact: a `.wait` answer consumes nothing. The chain
/// head is retained inside the device and retried by the next service call
/// before any younger chain is consumed, so guest memory, stream accounting
/// and ring publication are all untouched by the wait.

/// Control and status words of the sound wire protocol.
public enum VirtioSoundControl {
  public static let jackInfo: UInt32 = 1
  public static let pcmInfo: UInt32 = 0x0100
  public static let pcmSetParams: UInt32 = 0x0101
  public static let pcmPrepare: UInt32 = 0x0102
  public static let pcmRelease: UInt32 = 0x0103
  public static let pcmStart: UInt32 = 0x0104
  public static let pcmStop: UInt32 = 0x0105
  public static let chmapInfo: UInt32 = 0x0200
}

public enum VirtioSoundStatus {
  public static let ok: UInt32 = 0x8000
  public static let badMessage: UInt32 = 0x8001
  public static let notSupported: UInt32 = 0x8002
  public static let ioError: UInt32 = 0x8003
}

public enum VirtioSoundStreamState: Equatable, Sendable {
  case idle, configured, prepared, started, stopped
}

/// One fixed PCM stream. Identifiers are the stream's configuration index;
/// the profile advertises only mono/stereo S16 at 48 kHz. `buffer`, `period`
/// and `frame` are byte counts committed by a successful SET_PARAMS, and
/// `pending` counts the bytes the host service currently owns.
public struct VirtioSoundStream: Equatable, Sendable {
  public let id: UInt32
  public let maxBuffer: UInt32
  public let input: Bool
  public internal(set) var state: VirtioSoundStreamState = .idle
  public internal(set) var period: UInt32 = 0
  public internal(set) var buffer: UInt32 = 0
  public internal(set) var frame: UInt32 = 0
  public internal(set) var pending: UInt32 = 0

  public init(id: UInt32, maxBuffer: UInt32, input: Bool) {
    self.id = id
    self.maxBuffer = maxBuffer
    self.input = input
  }

  /// Apply one PCM control message exactly as the wire contract requires.
  /// The trailing closure performs the host audio-service transition; the
  /// stream state commits only when it answers true, and false is IO_ERR.
  public mutating func control(
    _ message: [UInt8], granted: Bool,
    transition: (UInt32, UInt32, UInt32, UInt32) -> Bool
  ) -> UInt32 {
    if !granted { return VirtioSoundStatus.ioError }
    if message.count < 8 || le32(message[4..<8]) != id { return VirtioSoundStatus.badMessage }
    let operation = le32(message[0..<4])
    if operation == VirtioSoundControl.pcmSetParams {
      if message.count != 24
        || !(state == .idle || state == .configured || state == .prepared)
        || pending != 0
      {
        return VirtioSoundStatus.badMessage
      }
      let bytes = le32(message[8..<12])
      let step = le32(message[12..<16])
      let channels = UInt32(message[20])
      if channels < 1 || channels > 2 || message[21] != 5 || message[22] != 7 || message[23] != 0
        || le32(message[16..<20]) != 0
      {
        return VirtioSoundStatus.notSupported
      }
      if step == 0 || bytes < step || bytes > maxBuffer || bytes % step != 0
        || step % (channels * 2) != 0
      {
        return VirtioSoundStatus.badMessage
      }
      if !transition(operation, bytes, step, channels) { return VirtioSoundStatus.ioError }
      buffer = bytes
      period = step
      frame = channels * 2
      state = .configured
      return VirtioSoundStatus.ok
    }
    if message.count != 8 { return VirtioSoundStatus.badMessage }
    let next: VirtioSoundStreamState
    switch operation {
    case VirtioSoundControl.pcmPrepare:
      if state != .configured && state != .prepared { return VirtioSoundStatus.badMessage }
      next = .prepared
    case VirtioSoundControl.pcmRelease:
      if (state != .prepared && state != .stopped) || pending != 0 {
        return VirtioSoundStatus.badMessage
      }
      next = .configured
    case VirtioSoundControl.pcmStart:
      if state != .prepared && state != .stopped { return VirtioSoundStatus.badMessage }
      next = .started
    case VirtioSoundControl.pcmStop:
      if state != .started { return VirtioSoundStatus.badMessage }
      next = .stopped
    default:
      return VirtioSoundStatus.notSupported
    }
    if !transition(operation, buffer, period, frame / 2) { return VirtioSoundStatus.ioError }
    state = next
    return VirtioSoundStatus.ok
  }

  /// Pure admission check for one I/O message. The queue owner uses this
  /// before touching the host service so definite backpressure or an I/O
  /// error leaves both stream accounting and the descriptor head uncommitted.
  public func accepts(_ bytes: UInt32, receive: Bool, granted: Bool) -> Bool {
    granted && receive == input && (state == .prepared || state == .started) && frame != 0
      && bytes != 0 && bytes % frame == 0 && pending <= buffer && bytes <= buffer - pending
  }

  public mutating func submit(_ bytes: UInt32, receive: Bool, granted: Bool) -> Bool {
    guard accepts(bytes, receive: receive, granted: granted) else { return false }
    pending += bytes
    return true
  }

  /// Call after the host has consumed or filled the entire pinned transfer.
  public mutating func complete(_ bytes: UInt32) -> Bool {
    if bytes == 0 || bytes > pending || frame == 0 || bytes % frame != 0 { return false }
    pending -= bytes
    return true
  }
}

/// The output transfer ownership answer of the host audio service.
public enum VirtioSoundOutputAnswer: Equatable, Sendable {
  /// The complete frame bytes changed ownership exactly once.
  case consumed
  /// Definite pre-transfer backpressure: nothing changed hands.
  case wait
  case failure
}

/// The input production answer of the host audio service. A short frame
/// array is valid only when `final` is true, representing the end-of-stream
/// exception of the virtio receive queue.
public enum VirtioSoundInputAnswer: Equatable, Sendable {
  case frames([UInt8], final: Bool)
  case wait
  case failure
}

/// The VM-scoped host audio service behind one sound device. All calls are
/// serialized, nonblocking and atomic.
public protocol VirtioSoundBackend: Sendable {
  var soundGranted: Bool { get }
  /// Apply a PCM control transition in the host audio service. The stream
  /// state in the device commits only when this returns true.
  func soundTransition(
    stream: UInt32, operation: UInt32, bufferBytes: UInt32, periodBytes: UInt32,
    channels: UInt32
  ) -> Bool
  /// Consume the complete output frame bytes or consume nothing.
  func soundConsumeOutput(stream: UInt32, bytes: [UInt8]) -> VirtioSoundOutputAnswer
  /// Produce input frames for one posted receive buffer.
  func soundProduceInput(stream: UInt32, count: Int) -> VirtioSoundInputAnswer
}

public enum VirtioSoundError: Error, Equatable, Sendable {
  case controlRequestEmpty
  case controlResponseCapacityMissing
  case transmitShapeInvalid
  case receiveShapeInvalid
  case eventShapeInvalid
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// A queue chain head retained inside the sound device behind definite host
/// backpressure or, on the event queue, for the life of a reset generation.
/// The ring format is part of the value so a split and a packed retry can
/// never be confused.
private enum RetainedSoundChain: Equatable, Sendable {
  case split(VirtioDescriptorChain)
  case packed(PackedVirtqueueChain)
}

/// What one queue service call did. `.waiting` means a chain head is
/// retained inside the device behind definite host backpressure and nothing
/// was published; the next call retries it before consuming younger work.
public enum VirtioSoundQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// virtio sound device. Four virtqueues in the specification's order:
/// control, event, transmit and receive. The transport-independent state
/// machine owns the exact wire validation, stream accounting and ownership
/// boundaries; presentation over PCI/MSI-X or MMIO belongs to the transport.
public struct VirtioSoundDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 25
  public static let streamLimit = 64
  /// The device-wide pinned-I/O bound mirrored into payload validation.
  public static let ioByteLimit: UInt64 = 1 << 20

  /// A virtqueue in the specification's wire order.
  public enum Queue: Int, Equatable, Sendable {
    case control = 0
    case event = 1
    case transmit = 2
    case receive = 3
  }

  public private(set) var state: VirtioDeviceState
  public private(set) var controlQueue: SplitVirtqueue
  public private(set) var eventQueue: SplitVirtqueue
  public private(set) var transmitQueue: SplitVirtqueue
  public private(set) var receiveQueue: SplitVirtqueue
  public private(set) var packedControlQueue: PackedVirtqueue
  public private(set) var packedEventQueue: PackedVirtqueue
  public private(set) var packedTransmitQueue: PackedVirtqueue
  public private(set) var packedReceiveQueue: PackedVirtqueue
  public private(set) var streams: [VirtioSoundStream]
  private let initialStreams: [VirtioSoundStream]
  private var retainedTransmit: RetainedSoundChain?
  private var retainedReceive: RetainedSoundChain?
  private var retainedEvent: RetainedSoundChain?

  public init?(
    streams: [VirtioSoundStream],
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    guard (1...Self.streamLimit).contains(streams.count),
      streams.indices.allSatisfy({ streams[$0].id == UInt32($0) }),
      streams.allSatisfy({ $0.maxBuffer >= 2 && UInt64($0.maxBuffer) <= Self.ioByteLimit })
    else { return nil }
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    controlQueue = SplitVirtqueue()
    eventQueue = SplitVirtqueue()
    transmitQueue = SplitVirtqueue()
    receiveQueue = SplitVirtqueue()
    packedControlQueue = PackedVirtqueue()
    packedEventQueue = PackedVirtqueue()
    packedTransmitQueue = PackedVirtqueue()
    packedReceiveQueue = PackedVirtqueue()
    self.streams = streams
    initialStreams = streams
  }

  public mutating func reset() {
    state.reset()
    controlQueue.reset()
    eventQueue.reset()
    transmitQueue.reset()
    receiveQueue.reset()
    packedControlQueue.reset()
    packedEventQueue.reset()
    packedTransmitQueue.reset()
    packedReceiveQueue.reset()
    streams = initialStreams
    retainedTransmit = nil
    retainedReceive = nil
    retainedEvent = nil
  }

  /// Reset one virtqueue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The
  /// queue's available and used state returns to its default, including the
  /// broken state a protocol violation latched.
  ///
  /// What the reset drops is exactly ring state. Control commands complete
  /// inside their service call. Transmit and receive frames retained behind
  /// host backpressure are dropped without completion exactly as device
  /// reset cancels them: `.wait` means the host consumed or produced no
  /// frame bytes. The event queue's long-held buffer is also queue state;
  /// resetting the queue cancels it without fabricating a notification.
  /// Stream state committed through control commands, every other queue
  /// and the feature negotiation are untouched.
  public mutating func resetQueue(_ queue: Queue) throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioSoundError.ringResetNotNegotiated
    }
    switch queue {
    case .control:
      controlQueue.reset()
      packedControlQueue.reset()
    case .event:
      eventQueue.reset()
      packedEventQueue.reset()
      retainedEvent = nil
    case .transmit:
      transmitQueue.reset()
      packedTransmitQueue.reset()
      retainedTransmit = nil
    case .receive:
      receiveQueue.reset()
      packedReceiveQueue.reset()
      retainedReceive = nil
    }
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// The 16-byte configuration snapshot: zero jacks, the fixed stream count,
  /// zero channel maps and zero control elements.
  public func configurationBytes() -> [UInt8] {
    bytesLE32(0) + bytesLE32(UInt32(initialStreams.count)) + bytesLE32(0) + bytesLE32(0)
  }

  // MARK: - control queue

  private func pcmInfoPayload(start: UInt32, count: UInt32, stride: UInt32) -> [UInt8]? {
    guard count == 0 || stride >= 32, UInt64(stride) <= Self.ioByteLimit else { return nil }
    let length = count == 0 ? 0 : UInt64(count) * UInt64(stride)
    guard length <= Self.ioByteLimit else { return nil }
    var payload: [UInt8] = []
    if count == 0 { return payload }
    for item in 0..<Int(count) {
      var info = [UInt8](repeating: 0, count: Int(stride))
      let stream = streams[Int(start) + item]
      // One virtual HDA function group for the whole device.
      info[0] = 1
      // features: message transport only, no optional PCM features (zero).
      // formats: bit 5 is VIRTIO_SND_PCM_FMT_S16.
      info[8] = 1 << 5
      // rates: bit 7 is VIRTIO_SND_PCM_RATE_48000.
      info[16] = 1 << 7
      info[24] = stream.input ? 1 : 0
      info[25] = 1
      info[26] = 2
      payload.append(contentsOf: info)
    }
    return payload
  }

  /// Scatter a control response. When the payload does not fit the writable
  /// capacity next to its four status bytes, the payload is dropped whole; a
  /// success status degrades to BAD_MSG because a truncated information
  /// record is not a valid answer.
  private func controlCompletionBytes(
    status: UInt32, payload: [UInt8], writable: UInt64
  ) -> [UInt8] {
    var bytes = bytesLE32(status)
    if UInt64(payload.count) + 4 <= writable {
      bytes.append(contentsOf: payload)
    } else if status == VirtioSoundStatus.ok {
      bytes = bytesLE32(VirtioSoundStatus.badMessage)
    }
    return bytes
  }

  private func controlCompletion(
    status: UInt32, payload: [UInt8], writable: UInt64,
    into chain: VirtioDescriptorChain, memory: any VirtioMemory
  ) throws -> UInt64 {
    let bytes = controlCompletionBytes(status: status, payload: payload, writable: writable)
    try writeWritableBytes(bytes, at: 0, into: chain, memory: memory)
    return UInt64(bytes.count)
  }

  private func controlCompletion(
    status: UInt32, payload: [UInt8], writable: UInt64,
    into chain: PackedVirtqueueChain, memory: any VirtioMemory
  ) throws -> UInt64 {
    let bytes = controlCompletionBytes(status: status, payload: payload, writable: writable)
    try writeWritableBytes(bytes, at: 0, into: chain, memory: memory)
    return UInt64(bytes.count)
  }

  /// The exact control answer of one request message: the status the wire
  /// record carries and any information payload. Query validation is exact:
  /// information requests are 16 bytes, out-of-range start/count pairs are
  /// BAD_MSG, and jack/channel-map queries answer OK with an empty result
  /// because both item counts in this profile are zero.
  private mutating func controlAnswer(
    operation: UInt32, request: [UInt8], backend: any VirtioSoundBackend
  ) -> (status: UInt32, payload: [UInt8]) {
    if operation == VirtioSoundControl.pcmInfo {
      guard request.count == 16 else {
        return (VirtioSoundStatus.badMessage, [])
      }
      let start = le32(request[4..<8])
      let count = le32(request[8..<12])
      let stride = le32(request[12..<16])
      let total = UInt32(streams.count)
      guard start <= total, count <= total - start,
        let payload = pcmInfoPayload(start: start, count: count, stride: stride)
      else { return (VirtioSoundStatus.badMessage, []) }
      return (VirtioSoundStatus.ok, payload)
    }
    if operation == VirtioSoundControl.jackInfo || operation == VirtioSoundControl.chmapInfo {
      // Both item counts are zero in this profile; only the empty query is well formed.
      if request.count != 16 || le32(request[4..<8]) != 0 || le32(request[8..<12]) != 0 {
        return (VirtioSoundStatus.badMessage, [])
      }
      return (VirtioSoundStatus.ok, [])
    }
    if (VirtioSoundControl.pcmSetParams...VirtioSoundControl.pcmStop).contains(operation) {
      guard request.count >= 8 else { return (VirtioSoundStatus.badMessage, []) }
      let streamID = le32(request[4..<8])
      guard streamID < UInt32(streams.count) else { return (VirtioSoundStatus.badMessage, []) }
      let index = Int(streamID)
      let status = streams[index].control(request, granted: backend.soundGranted) {
        operation, buffer, period, channels in
        backend.soundTransition(
          stream: streamID, operation: operation, bufferBytes: buffer,
          periodBytes: period, channels: channels)
      }
      return (status, [])
    }
    return (VirtioSoundStatus.notSupported, [])
  }

  /// Service one controlq entry.
  @discardableResult
  public mutating func processControl(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioSoundBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    guard let chain = try controlQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes != 0 else { throw VirtioSoundError.controlRequestEmpty }
    guard chain.writableBytes >= 4 else { throw VirtioSoundError.controlResponseCapacityMissing }

    let request = try gatherReadableBytes(chain, memory: memory)
    guard request.count >= 4 else { throw VirtioSoundError.controlRequestEmpty }
    let answer = controlAnswer(operation: le32(request[0..<4]), request: request, backend: backend)
    let usedLength = try controlCompletion(
      status: answer.status, payload: answer.payload, writable: chain.writableBytes,
      into: chain, memory: memory)
    return try controlQueue.complete(
      chain, bytesWritten: usedLength, layout: layout,
      memory: memory, features: state.acceptedFeatures)
  }

  /// Service one controlq entry of a packed ring selected by feature
  /// negotiation. Query validation, the exact answer bytes and the payload
  /// truncation degradation are the split-ring behavior; only availability
  /// detection and the one used descriptor's placement are packed-ring
  /// operations.
  @discardableResult
  public mutating func processControlPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioSoundBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    guard let chain = try packedControlQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes != 0 else { throw VirtioSoundError.controlRequestEmpty }
    guard chain.writableBytes >= 4 else { throw VirtioSoundError.controlResponseCapacityMissing }

    let request = try gatherReadableBytes(chain, memory: memory)
    guard request.count >= 4 else { throw VirtioSoundError.controlRequestEmpty }
    let answer = controlAnswer(operation: le32(request[0..<4]), request: request, backend: backend)
    let usedLength = try controlCompletion(
      status: answer.status, payload: answer.payload, writable: chain.writableBytes,
      into: chain, memory: memory)
    return try packedControlQueue.complete(
      chain, bytesWritten: usedLength, layout: layout,
      memory: memory, features: state.acceptedFeatures)
  }

  // MARK: - stream I/O queues

  private func ioCompletion(
    status: UInt32, frames: [UInt8],
    into chain: VirtioDescriptorChain, memory: any VirtioMemory
  ) throws -> UInt64 {
    var body = frames
    body.append(contentsOf: bytesLE32(status) + bytesLE32(0))
    try writeWritableBytes(body, at: 0, into: chain, memory: memory)
    return UInt64(body.count)
  }

  private func ioCompletion(
    status: UInt32, frames: [UInt8],
    into chain: PackedVirtqueueChain, memory: any VirtioMemory
  ) throws -> UInt64 {
    var body = frames
    body.append(contentsOf: bytesLE32(status) + bytesLE32(0))
    try writeWritableBytes(body, at: 0, into: chain, memory: memory)
    return UInt64(body.count)
  }

  private struct IOShape {
    var readable: UInt64 = 0
    var writable: UInt64 = 0
  }

  private static func shape(_ segments: [VirtioDescriptorSegment]) -> IOShape {
    var shape = IOShape()
    for segment in segments {
      if segment.writable {
        shape.writable += segment.length
      } else {
        shape.readable += segment.length
      }
    }
    return shape
  }

  /// Service one transmitq entry. A transmit message is a four-byte stream
  /// header followed by the output frame bytes in driver-readable memory and
  /// exactly eight device-writable bytes for the trailing status record.
  /// Frame bytes change ownership only when the host consumes the complete
  /// message; `.wait` retains the chain head inside the device.
  public mutating func processTransmit(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioSoundBackend
  ) throws -> VirtioSoundQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    let chain: VirtioDescriptorChain
    if case .split(let retained)? = retainedTransmit {
      chain = retained
    } else if retainedTransmit != nil {
      throw VirtioSoundError.ringModeNotNegotiated
    } else {
      guard let popped = try transmitQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      chain = popped
    }
    let sizes = Self.shape(chain.segments)
    guard sizes.readable > 4, sizes.writable == 8 else {
      throw VirtioSoundError.transmitShapeInvalid
    }

    let request = try gatherReadableBytes(chain, memory: memory)
    let streamID = le32(request[0..<4])
    guard streamID < UInt32(streams.count) else {
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try transmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
    let index = Int(streamID)
    guard !streams[index].input else {
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try transmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }

    let frames = Array(request.dropFirst(4))
    guard UInt64(frames.count) <= UInt64(UInt32.max),
      streams[index].accepts(UInt32(frames.count), receive: false, granted: backend.soundGranted)
    else {
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try transmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }

    switch backend.soundConsumeOutput(stream: streamID, bytes: frames) {
    case .wait:
      retainedTransmit = .split(chain)
      return .waiting
    case .failure:
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try transmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    case .consumed:
      retainedTransmit = nil
      let count = UInt32(frames.count)
      guard streams[index].submit(count, receive: false, granted: backend.soundGranted),
        streams[index].complete(count)
      else { throw VirtioSoundError.transmitShapeInvalid }
      let used = try ioCompletion(
        status: VirtioSoundStatus.ok, frames: [], into: chain, memory: memory)
      let interrupt = try transmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }

  /// Service one transmitq entry of a packed ring selected by feature
  /// negotiation. Frame ownership, stream accounting, exact completion bytes
  /// and backpressure retention are the split-ring behavior; only
  /// availability detection, list metadata and the one used descriptor's
  /// placement are packed-ring operations.
  public mutating func processTransmitPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioSoundBackend
  ) throws -> VirtioSoundQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    let chain: PackedVirtqueueChain
    if case .packed(let retained)? = retainedTransmit {
      chain = retained
    } else if retainedTransmit != nil {
      throw VirtioSoundError.ringModeNotNegotiated
    } else {
      guard let popped = try packedTransmitQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      chain = popped
    }
    let sizes = Self.shape(chain.segments)
    guard sizes.readable > 4, sizes.writable == 8 else {
      throw VirtioSoundError.transmitShapeInvalid
    }

    let request = try gatherReadableBytes(chain, memory: memory)
    let streamID = le32(request[0..<4])
    guard streamID < UInt32(streams.count) else {
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try packedTransmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
    let index = Int(streamID)
    guard !streams[index].input else {
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try packedTransmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }

    let frames = Array(request.dropFirst(4))
    guard UInt64(frames.count) <= UInt64(UInt32.max),
      streams[index].accepts(UInt32(frames.count), receive: false, granted: backend.soundGranted)
    else {
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try packedTransmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }

    switch backend.soundConsumeOutput(stream: streamID, bytes: frames) {
    case .wait:
      retainedTransmit = .packed(chain)
      return .waiting
    case .failure:
      retainedTransmit = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try packedTransmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    case .consumed:
      retainedTransmit = nil
      let count = UInt32(frames.count)
      guard streams[index].submit(count, receive: false, granted: backend.soundGranted),
        streams[index].complete(count)
      else { throw VirtioSoundError.transmitShapeInvalid }
      let used = try ioCompletion(
        status: VirtioSoundStatus.ok, frames: [], into: chain, memory: memory)
      let interrupt = try packedTransmitQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }

  /// Service one receiveq entry. A receive post is exactly four readable
  /// header bytes and writable capacity for frames plus the eight-byte
  /// trailing status. Posts are filled completely except for an explicit
  /// final short input; capacity beyond the stream buffer is an I/O error
  /// rather than a truncation the wire format cannot represent.
  public mutating func processReceive(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioSoundBackend
  ) throws -> VirtioSoundQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    let chain: VirtioDescriptorChain
    if case .split(let retained)? = retainedReceive {
      chain = retained
    } else if retainedReceive != nil {
      throw VirtioSoundError.ringModeNotNegotiated
    } else {
      guard let popped = try receiveQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      chain = popped
    }
    let sizes = Self.shape(chain.segments)
    guard sizes.readable == 4, sizes.writable > 8 else {
      throw VirtioSoundError.receiveShapeInvalid
    }

    let request = try gatherReadableBytes(chain, memory: memory)
    let streamID = le32(request[0..<4])

    func completeIOError() throws -> VirtioSoundQueueResult {
      retainedReceive = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try receiveQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }

    guard streamID < UInt32(streams.count), streams[Int(streamID)].input else {
      return try completeIOError()
    }
    let index = Int(streamID)
    let capacity = sizes.writable - 8
    guard capacity <= UInt64(UInt32.max),
      streams[index].accepts(UInt32(capacity), receive: true, granted: backend.soundGranted)
    else {
      return try completeIOError()
    }

    switch backend.soundProduceInput(stream: streamID, count: Int(capacity)) {
    case .wait:
      retainedReceive = .split(chain)
      return .waiting
    case .failure:
      return try completeIOError()
    case .frames(let frames, let final):
      guard frames.count <= Int(capacity), !frames.isEmpty,
        frames.count == Int(capacity) || final,
        streams[index].frame != 0 && frames.count % Int(streams[index].frame) == 0,
        streams[index].submit(UInt32(frames.count), receive: true, granted: backend.soundGranted),
        streams[index].complete(UInt32(frames.count))
      else {
        return try completeIOError()
      }
      retainedReceive = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ok, frames: frames, into: chain, memory: memory)
      let interrupt = try receiveQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }

  /// Service one receiveq entry of a packed ring selected by feature
  /// negotiation. The exact post shape, fill rules, end-of-stream short
  /// input and backpressure retention are the split-ring behavior; only
  /// availability detection, list metadata and the one used descriptor's
  /// placement are packed-ring operations.
  public mutating func processReceivePacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioSoundBackend
  ) throws -> VirtioSoundQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    let chain: PackedVirtqueueChain
    if case .packed(let retained)? = retainedReceive {
      chain = retained
    } else if retainedReceive != nil {
      throw VirtioSoundError.ringModeNotNegotiated
    } else {
      guard let popped = try packedReceiveQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      chain = popped
    }
    let sizes = Self.shape(chain.segments)
    guard sizes.readable == 4, sizes.writable > 8 else {
      throw VirtioSoundError.receiveShapeInvalid
    }

    let request = try gatherReadableBytes(chain, memory: memory)
    let streamID = le32(request[0..<4])

    func completeIOError() throws -> VirtioSoundQueueResult {
      retainedReceive = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ioError, frames: [], into: chain, memory: memory)
      let interrupt = try packedReceiveQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }

    guard streamID < UInt32(streams.count), streams[Int(streamID)].input else {
      return try completeIOError()
    }
    let index = Int(streamID)
    let capacity = sizes.writable - 8
    guard capacity <= UInt64(UInt32.max),
      streams[index].accepts(UInt32(capacity), receive: true, granted: backend.soundGranted)
    else {
      return try completeIOError()
    }

    switch backend.soundProduceInput(stream: streamID, count: Int(capacity)) {
    case .wait:
      retainedReceive = .packed(chain)
      return .waiting
    case .failure:
      return try completeIOError()
    case .frames(let frames, let final):
      guard frames.count <= Int(capacity), !frames.isEmpty,
        frames.count == Int(capacity) || final,
        streams[index].frame != 0 && frames.count % Int(streams[index].frame) == 0,
        streams[index].submit(UInt32(frames.count), receive: true, granted: backend.soundGranted),
        streams[index].complete(UInt32(frames.count))
      else {
        return try completeIOError()
      }
      retainedReceive = nil
      let used = try ioCompletion(
        status: VirtioSoundStatus.ok, frames: frames, into: chain, memory: memory)
      let interrupt = try packedReceiveQueue.complete(
        chain, bytesWritten: used, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
  }

  /// Service one eventq entry. No jack, PCM-period, xrun or control-element
  /// event surface is offered, so a correctly posted event buffer stays owned
  /// by the device: completing it empty would fabricate a notification the
  /// host never raised. The first valid buffer is retained for the life of
  /// the device reset generation and younger buffers are never consumed.
  public mutating func processEvent(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioSoundQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    if retainedEvent != nil {
      guard case .split? = retainedEvent else {
        throw VirtioSoundError.ringModeNotNegotiated
      }
      return .waiting
    }
    guard let chain = try eventQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return .idle }
    let sizes = Self.shape(chain.segments)
    guard sizes.readable == 0, sizes.writable >= 8 else {
      throw VirtioSoundError.eventShapeInvalid
    }
    retainedEvent = .split(chain)
    return .waiting
  }

  /// Service one eventq entry of a packed ring selected by feature
  /// negotiation. The device-lifetime buffer retention is exactly the
  /// split-ring behavior; only availability detection is a packed-ring
  /// operation.
  public mutating func processEventPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioSoundQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioSoundError.ringModeNotNegotiated
    }
    if retainedEvent != nil {
      guard case .packed? = retainedEvent else {
        throw VirtioSoundError.ringModeNotNegotiated
      }
      return .waiting
    }
    guard let chain = try packedEventQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return .idle }
    let sizes = Self.shape(chain.segments)
    guard sizes.readable == 0, sizes.writable >= 8 else {
      throw VirtioSoundError.eventShapeInvalid
    }
    retainedEvent = .packed(chain)
    return .waiting
  }
}
