// Virtio 1.3 §5.14 sound device over the modern PCI transport. tvmm's
// profile is message-based PCM only: no shared-memory transport, jacks,
// channel maps, control elements, or event generation. The host object is
// the audio-service endpoint granted to this one VM; all data-plane calls are
// serialized, nonblocking and atomic — `.wait` consumes nothing and retains
// the descriptor head, while completion means every frame changed ownership.
public enum SoundIoAnswer: Equatable {
  case completed, wait, failure
}

public enum SoundInputAnswer: Equatable {
  case frames([UInt8], final: Bool), wait, failure
}

public protocol SoundHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  var audioGranted: Bool { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  /// Apply a PCM control transition in the host audio service. The stream
  /// state in tvmm commits only when this returns true; false is VIRTIO_SND_S_IO_ERR.
  /// Stopped-state restore reaches the recorded lifecycle through the same
  /// atomic transitions before the guest may run. Audio bytes whose ownership
  /// already completed into the service are outside the machine record, just
  /// as input not yet produced by the service is.
  func transition(stream: UInt64, operation: UInt64, bufferBytes: UInt64, periodBytes: UInt64,
    channels: UInt64) -> Bool
  /// Consume the complete output frame bytes or consume nothing. This is the
  /// point at which virtio ownership transfers to the device/host service.
  func consumeOutput(stream: UInt64, bytes: [UInt8]) -> SoundIoAnswer
  /// Produce input frames. A short frame array is valid only when `final` is
  /// true, representing the end-of-stream exception in §5.14.6.8.2.
  func produceInput(stream: UInt64, count: Int) -> SoundInputAnswer
  func schedule(queue: Int, waitingForAudio: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

public struct VirtioSound {
  public let function: VirtioPCIFunction
  public let streamCount: Int
  private let backend: SoundBackend

  public static let streamLimit = 64

  public init?(queueSize: UInt16, vectors: UInt16, streams: [PcmStream], host: any SoundHost) {
    guard (1...Self.streamLimit).contains(streams.count),
      streams.indices.allSatisfy({ streams[$0].id == UInt64($0) }),
      streams.allSatisfy({ $0.maxBuffer >= 2 && $0.maxBuffer <= DeviceIoLimit.bytes })
    else { return nil }
    let backend = SoundBackend(host, streams: streams)
    guard
      let function = VirtioPCIFunction(
        device: 25, classCode: 0x040100,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures,
        queues: [queueSize, queueSize, queueSize, queueSize], vectors: vectors,
        configLength: 16, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    streamCount = streams.count
    backend.function = function
  }

  /// Retry one queue after host-audio readiness. Called on the serialized VM
  /// device loop; a second guest kick is never required for a retained head.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue)
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  private static let ok: UInt64 = 0x8000
  private static let badMessage: UInt64 = 0x8001
  private static let notSupported: UInt64 = 0x8002
  private static let ioError: UInt64 = 0x8003

  private static func le32(_ value: UInt64) -> [UInt8] {
    [
      UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255),
      UInt8((value >> 24) & 255),
    ]
  }

  private static func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
    for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }

  private static func put64(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
    for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }

  /// Validate the byte-stream shape before pinning. `descriptorChain` already
  /// enforces readable-before-writable order; repeating it here keeps direct
  /// composition of the transfer function fail-closed as well.
  fileprivate static func shape(_ segments: [Segment]) -> (readable: UInt64, writable: UInt64)? {
    var readable: UInt64 = 0
    var writable: UInt64 = 0
    var writableSeen = false
    for span in segments {
      guard span.length <= DeviceIoLimit.bytes,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address,
        !writableSeen || span.writable
      else { return nil }
      writableSeen = writableSeen || span.writable
      if span.writable {
        guard span.length <= DeviceIoLimit.bytes - writable else { return nil }
        writable += span.length
      } else {
        guard span.length <= DeviceIoLimit.bytes - readable else { return nil }
        readable += span.length
      }
    }
    return (readable, writable)
  }

  private static func controlCompletion(
    status: UInt64, payload: [UInt8], writable: UInt64, segments: [Segment],
    host: any SoundHost
  ) -> QueueTransfer {
    var bytes = le32(status)
    var finalStatus = status
    if UInt64(payload.count) + 4 <= writable {
      bytes.append(contentsOf: payload)
    } else if status == ok {
      finalStatus = badMessage
      bytes = le32(finalStatus)
    }
    guard scatterDeviceReply(segments, bytes, host.writeByte) else { return .invalid }
    return .complete(UInt64(bytes.count))
  }

  private static func pcmInfoPayload(
    streams: [PcmStream], start: UInt64, count: UInt64, stride: UInt64
  ) -> [UInt8]? {
    guard count == 0 || stride >= 32, count <= UInt64(streams.count),
      stride <= DeviceIoLimit.bytes
    else { return nil }
    let length = count == 0 ? 0 : count * stride
    guard length <= DeviceIoLimit.bytes else { return nil }
    var payload: [UInt8] = []
    if count == 0 { return payload }
    for item in 0..<Int(count) {
      var info = [UInt8](repeating: 0, count: Int(stride))
      let stream = streams[Int(start) + item]
      put32(&info, 0, 1)  // One virtual HDA function group for the whole device.
      put32(&info, 4, 0)  // Message transport; no optional PCM features.
      put64(&info, 8, 1 << 5)  // VIRTIO_SND_PCM_FMT_S16
      put64(&info, 16, 1 << 7)  // VIRTIO_SND_PCM_RATE_48000
      info[24] = stream.input ? 1 : 0
      info[25] = 1
      info[26] = 2
      payload.append(contentsOf: info)
    }
    return payload
  }

  static func controlTransfer(
    segments: [Segment], streams: inout [PcmStream], host: any SoundHost,
    inputOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    guard let sizes = shape(segments), sizes.readable != 0, sizes.writable >= 4 else {
      return .invalid
    }
    return host.withPinnedPayload(segments) {
      let request: [UInt8]
      if let override = inputOverride {
        guard UInt64(override.count) == sizes.readable else { return .invalid }
        request = override
      } else {
        guard let gathered = gatherDeviceRequest(segments, host.readByte) else { return .invalid }
        request = gathered
        snapshot?(gathered)
      }
      guard request.count >= 4 else { return .invalid }
      let operation = vword(request, 0, 4)
      if operation == 0x0100 {  // VIRTIO_SND_R_PCM_INFO
        guard request.count == 16 else {
          return controlCompletion(
            status: badMessage, payload: [], writable: sizes.writable, segments: segments,
            host: host)
        }
        let start = vword(request, 4, 4)
        let count = vword(request, 8, 4)
        let stride = vword(request, 12, 4)
        let total = UInt64(streams.count)
        guard start <= total, count <= total - start else {
          return controlCompletion(
            status: badMessage, payload: [], writable: sizes.writable, segments: segments,
            host: host)
        }
        guard let payload = pcmInfoPayload(streams: streams, start: start, count: count, stride: stride)
        else {
          return controlCompletion(
            status: badMessage, payload: [], writable: sizes.writable, segments: segments,
            host: host)
        }
        return controlCompletion(
          status: ok, payload: payload, writable: sizes.writable, segments: segments, host: host)
      }

      if operation == 1 || operation == 0x0200 {  // jack/chmap information: both counts are zero
        guard request.count == 16, vword(request, 4, 4) == 0, vword(request, 8, 4) == 0
        else {
          return controlCompletion(
            status: badMessage, payload: [], writable: sizes.writable, segments: segments,
            host: host)
        }
        return controlCompletion(
          status: ok, payload: [], writable: sizes.writable, segments: segments, host: host)
      }

      guard (0x0101...0x0105).contains(operation) else {
        return controlCompletion(
          status: notSupported, payload: [], writable: sizes.writable, segments: segments,
          host: host)
      }
      guard request.count >= 8 else {
        return controlCompletion(
          status: badMessage, payload: [], writable: sizes.writable, segments: segments,
          host: host)
      }
      let streamID = vword(request, 4, 4)
      guard streamID < UInt64(streams.count) else {
        return controlCompletion(
          status: badMessage, payload: [], writable: sizes.writable, segments: segments,
          host: host)
      }
      let index = Int(streamID)
      let status = streams[index].control(request, host.audioGranted) {
        operation, buffer, period, channels in
        host.transition(
          stream: streamID, operation: operation, bufferBytes: buffer, periodBytes: period,
          channels: channels)
      }
      return controlCompletion(
        status: status, payload: [], writable: sizes.writable, segments: segments, host: host)
    }
  }

  private static func pcmStatus(_ status: UInt64, latency: UInt64) -> [UInt8] {
    le32(status) + le32(latency)
  }

  private static func ioCompletion(
    status: UInt64, frames: [UInt8], segments: [Segment], host: any SoundHost
  ) -> QueueTransfer {
    var body = frames
    body.append(contentsOf: pcmStatus(status, latency: 0))
    guard scatterDeviceReply(segments, body, host.writeByte) else { return .invalid }
    return .complete(UInt64(body.count))
  }

  static func ioTransfer(
    queue: Int, segments: [Segment], streams: inout [PcmStream], host: any SoundHost,
    inputOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    guard queue == 2 || queue == 3, let sizes = shape(segments) else { return .invalid }
    if queue == 2 {
      guard sizes.readable > 4, sizes.writable == 8 else { return .invalid }
    } else {
      guard sizes.readable == 4, sizes.writable > 8 else { return .invalid }
    }

    return host.withPinnedPayload(segments) {
      let request: [UInt8]
      if let override = inputOverride {
        guard UInt64(override.count) == sizes.readable else { return .invalid }
        request = override
      } else {
        guard let gathered = gatherDeviceRequest(segments, host.readByte) else { return .invalid }
        request = gathered
        snapshot?(gathered)
      }
      guard request.count >= 4 else { return .invalid }
      let streamID = vword(request, 0, 4)
      guard streamID < UInt64(streams.count) else {
        return ioCompletion(status: ioError, frames: [], segments: segments, host: host)
      }
      let index = Int(streamID)
      let input = queue == 3
      guard streams[index].input == input else {
        return ioCompletion(status: ioError, frames: [], segments: segments, host: host)
      }

      if queue == 2 {
        let frames = Array(request.dropFirst(4))
        guard streams[index].accepts(UInt64(frames.count), false, host.audioGranted) else {
          return ioCompletion(status: ioError, frames: [], segments: segments, host: host)
        }
        switch host.consumeOutput(stream: streamID, bytes: frames) {
        case .wait: return .waitForHost
        case .failure:
          return ioCompletion(status: ioError, frames: [], segments: segments, host: host)
        case .completed:
          guard streams[index].submit(UInt64(frames.count), false, true),
            streams[index].complete(UInt64(frames.count))
          else { return .invalid }
          return ioCompletion(status: ok, frames: [], segments: segments, host: host)
        }
      }

      let capacity = sizes.writable - 8
      guard capacity <= UInt64(Int.max),
        streams[index].accepts(capacity, true, host.audioGranted)
      else {
        return ioCompletion(status: ioError, frames: [], segments: segments, host: host)
      }
      switch host.produceInput(stream: streamID, count: Int(capacity)) {
      case .wait: return .waitForHost
      case .failure:
        return ioCompletion(status: ioError, frames: [], segments: segments, host: host)
      case .frames(let frames, let final):
        guard frames.count <= Int(capacity), !frames.isEmpty,
          frames.count == Int(capacity) || final,
          streams[index].frame != 0 && UInt64(frames.count) % streams[index].frame == 0,
          streams[index].submit(UInt64(frames.count), true, true),
          streams[index].complete(UInt64(frames.count))
        else {
          return ioCompletion(status: ioError, frames: [], segments: segments, host: host)
        }
        return ioCompletion(status: ok, frames: frames, segments: segments, host: host)
      }
    }
  }

  static func transfer(
    queue: Int, segments: [Segment], streams: inout [PcmStream], host: any SoundHost,
    inputOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    switch queue {
    case 0:
      return controlTransfer(
        segments: segments, streams: &streams, host: host,
        inputOverride: inputOverride, snapshot: snapshot)
    case 1:
      // No jack, PCM-period, xrun or control-element event surface is offered.
      // Keep a correctly posted event buffer owned by the device; completing it
      // empty would fabricate a notification the host never raised.
      guard let sizes = shape(segments), sizes.readable == 0, sizes.writable >= 8 else {
        return .invalid
      }
      return .waitForHost
    case 2, 3:
      return ioTransfer(
        queue: queue, segments: segments, streams: &streams, host: host,
        inputOverride: inputOverride, snapshot: snapshot)
    default:
      return .invalid
    }
  }
}

private func soundStateByte(_ state: AudioState) -> UInt64 {
  switch state {
  case .idle: return 0
  case .configured: return 1
  case .prepared: return 2
  case .started: return 3
  case .stopped: return 4
  }
}

private func soundState(byte: UInt64) -> AudioState? {
  switch byte {
  case 0: return .idle
  case 1: return .configured
  case 2: return .prepared
  case 3: return .started
  case 4: return .stopped
  default: return nil
  }
}

private func soundLE32(_ value: UInt64) -> [UInt8] {
  [
    UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255),
    UInt8((value >> 24) & 255),
  ]
}

/// One PCM stream's device-visible stopped state. `pending` travels so the
/// record format has a place for the stream accounting invariant; the present
/// atomic data plane never exposes a nonzero value and refuses one rather
/// than inventing the bytes it would represent.
private struct SoundStreamStoppedState {
  var state: AudioState
  var buffer: UInt64
  var period: UInt64
  var frame: UInt64
  var pending: UInt64
}

/// The decoded chain and immutable input bytes of one queue head retained
/// behind pre-transfer host-audio backpressure. The bytes travel in the
/// record because the uncompleted driver can still overwrite their memory;
/// a maximal waiting message can therefore make the logical record too large
/// for one revision-1 migration state frame, which migration refuses closed.
/// The event queue has no input bytes; its permanent wait is still
/// exactly-once device state because the buffer remains uncompleted.
private struct SoundWaitingStoppedState {
  var head: UInt64
  var segments: [Segment]
  var input: [UInt8]?
}

private struct SoundStoppedRecord {
  var master: Bool
  var queues: [QueueState?]
  var streams: [SoundStreamStoppedState]
  var waiting: [Int: SoundWaitingStoppedState]
}

private final class SoundBackend: VirtioPCIBackend {
  let host: any SoundHost
  let initialStreams: [PcmStream]
  var streams: [PcmStream]
  weak var function: VirtioPCIFunction?
  var pumps: [QueuePump?] = [nil, nil, nil, nil]
  /// The exact guest input bytes of each data/control queue's retained head.
  /// Host-audio backpressure is pre-transfer backpressure, so a retry must
  /// not reinterpret a stream identifier or output frame bytes the still-
  /// uncompleted driver could have overwritten.
  var retainedInputs: [Int: [UInt8]] = [:]
  var master = false
  var ram: GuestAperture { host.ram }

  init(_ host: any SoundHost, streams: [PcmStream]) {
    self.host = host
    initialStreams = streams
    self.streams = streams
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard pumps.indices.contains(queue), pumps[queue] == nil,
      host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    guard pumps.indices.contains(queue) else { return false }
    pumps[queue] = nil
    // Host-audio backpressure is pre-transfer, so this queue's retained input
    // is cancelled without consuming bytes or changing stream state. Stream
    // state committed by completed control requests is device state and
    // survives the individual queue reset.
    retainedInputs[queue] = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps = [nil, nil, nil, nil]
    // Reset is the cancellation point of pre-transfer backpressure. No audio
    // bytes changed ownership for these messages, so their snapshots are
    // dropped with the queue pumps rather than replayed into a new stream.
    retainedInputs.removeAll()
    streams = initialStreams
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for queue in pumps.indices where queue != 1 && pumps[queue] != nil {
        host.schedule(queue: queue, waitingForAudio: false)
      }
    }
    return true
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard master, let function, pumps.indices.contains(queue), var pump = pumps[queue]
    else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        var gathered: [UInt8]?
        let transfer = VirtioSound.transfer(
          queue: queue, segments: segments, streams: &streams, host: host,
          inputOverride: retainedInputs[queue], snapshot: { gathered = $0 })
        if transfer == .waitForHost {
          if retainedInputs[queue] == nil { retainedInputs[queue] = gathered }
        } else {
          retainedInputs[queue] = nil
        }
        return transfer
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    // Eventq waits are permanent in this no-events profile, not a host-readiness
    // condition; scheduling them would create a device-loop livelock.
    if queue != 1 && (result == .waiting || result == .reschedule) {
      host.schedule(queue: queue, waitingForAudio: result == .waiting)
    }
    return result != .broken && delivered
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4].contains(width), offset >= 0, offset + width <= 16 else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      let at = offset + byte
      let source: UInt64 = at >= 4 && at < 8 ? UInt64(initialStreams.count) : 0
      result |= UInt64(UInt8(truncatingIfNeeded: source >> ((at % 4) * 8))) << (byte * 8)
    }
    return result
  }

  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // A fresh restore target has no guest-committed stream state. Consumed
  // output and input the host has not produced yet are outside the machine's
  // ownership boundary; the stream facts below are the device state from
  // which host stream ownership is recreated.
  private var streamsAreIdle: Bool {
    guard retainedInputs.isEmpty else { return false }
    return streams.allSatisfy {
      $0.state == .idle && $0.period == 0 && $0.buffer == 0 && $0.frame == 0 && $0.pending == 0
    }
  }

  private func waitingShape(queue: Int, segments: [Segment], layout: SplitQueueLayout? = nil)
    -> (readable: UInt64, writable: UInt64)?
  {
    guard queue != 0, !segments.isEmpty,
      let layout, segments.count <= Int(layout.size),
      segments.allSatisfy({ containsSpan(ram, $0.address, $0.length) }),
      let sizes = VirtioSound.shape(segments)
    else { return nil }
    switch queue {
    case 1:
      guard sizes.readable == 0, sizes.writable >= 8 else { return nil }
    case 2:
      guard sizes.readable > 4, sizes.writable == 8 else { return nil }
    case 3:
      guard sizes.readable == 4, sizes.writable > 8 else { return nil }
    default:
      return nil
    }
    return sizes
  }

  private func validStoppedStream(_ record: SoundStreamStoppedState, matching initial: PcmStream)
    -> Bool
  {
    // The data plane is atomic: ownership of a message moves only in the same
    // serialized transfer that completes it. A nonzero pending count therefore
    // has no byte sequence this record could carry and is refused.
    guard record.pending == 0 else { return false }
    if record.state == .idle {
      return record.buffer == 0 && record.period == 0 && record.frame == 0
    }
    guard record.buffer <= initial.maxBuffer, record.buffer <= UInt64(UInt32.max),
      record.period <= UInt64(UInt32.max), record.period != 0,
      record.buffer >= record.period, record.buffer % record.period == 0,
      record.frame == 2 || record.frame == 4,
      record.period % record.frame == 0
    else { return false }
    return true
  }

  private func streamRecord(_ stream: PcmStream) -> SoundStreamStoppedState {
    SoundStreamStoppedState(
      state: stream.state, buffer: stream.buffer, period: stream.period,
      frame: stream.frame, pending: stream.pending)
  }

  private func encodeStoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function),
      streams.count == initialStreams.count,
      streams.indices.allSatisfy({ validStoppedStream(streamRecord(streams[$0]), matching: initialStreams[$0]) })
    else { return nil }

    var waiting: [Int: SoundWaitingStoppedState] = [:]
    for queue in pumps.indices {
      guard let pump = pumps[queue] else { continue }
      let head = pump.stoppedWaitingHead
      let segments = pump.stoppedWaitingSegments
      guard (head == nil) == (segments == nil) else { return nil }
      guard let head, let segments else { continue }
      guard let function, function.common.queues.indices.contains(queue),
        let sizes = waitingShape(
          queue: queue, segments: segments, layout: function.common.queues[queue])
      else { return nil }
      if queue == 1 {
        guard retainedInputs[queue] == nil else { return nil }
        waiting[queue] = SoundWaitingStoppedState(head: head, segments: segments, input: nil)
      } else {
        guard let input = retainedInputs[queue], UInt64(input.count) == sizes.readable
        else { return nil }
        waiting[queue] = SoundWaitingStoppedState(head: head, segments: segments, input: input)
      }
    }
    guard retainedInputs.keys.allSatisfy({ waiting[$0] != nil }) else { return nil }

    var out = StateWriter()
    out.put(counted: encodeQueues(pumps, master: master))
    out.put(UInt64(streams.count), 1)
    for stream in streams {
      let record = streamRecord(stream)
      out.put(soundStateByte(record.state), 1)
      out.put(record.buffer, 8)
      out.put(record.period, 8)
      out.put(record.frame, 8)
      out.put(record.pending, 8)
    }
    var mask: UInt64 = 0
    for queue in waiting.keys { mask |= UInt64(1) << UInt64(queue) }
    out.put(mask, 1)
    for queue in 0..<4 {
      guard let record = waiting[queue] else { continue }
      out.put(record.head, 2)
      out.put(UInt64(record.segments.count), 2)
      for segment in record.segments {
        out.put(segment.address, 8)
        out.put(segment.length, 8)
        out.put(segment.writable)
      }
      out.put(record.input != nil)
      if let input = record.input { out.put(counted: input) }
    }
    return out.bytes
  }

  private func decodeStoppedState(_ bytes: [UInt8], layouts: [SplitQueueLayout])
    -> SoundStoppedRecord?
  {
    // The first stopped-state format was exactly the fixed 27-byte queue
    // record and existed only for an idle, unretained device. Keep accepting
    // that whole record; the extended format instead carries the queue record
    // as a counted field because variable-length stream and retention state
    // follows it.
    if bytes.count == 3 + 6 * 4, layouts.count >= 4,
      let legacy = decodeQueues(bytes, count: 4, layouts: layouts)
    {
      return SoundStoppedRecord(
        master: legacy.master, queues: legacy.queues,
        streams: initialStreams.map { _ in
          SoundStreamStoppedState(state: .idle, buffer: 0, period: 0, frame: 0, pending: 0)
        }, waiting: [:])
    }

    var input = StateReader(bytes)
    let positions = input.counted()
    guard let decoded = decodeQueues(positions, count: 4, layouts: layouts),
      layouts.count >= 4
    else { return nil }

    let streamCount = Int(input.take(1))
    guard streamCount == initialStreams.count else { return nil }
    var streamRecords: [SoundStreamStoppedState] = []
    for index in 0..<streamCount {
      guard let state = soundState(byte: input.take(1)) else { return nil }
      let record = SoundStreamStoppedState(
        state: state, buffer: input.take(8), period: input.take(8),
        frame: input.take(8), pending: input.take(8))
      guard validStoppedStream(record, matching: initialStreams[index]) else { return nil }
      streamRecords.append(record)
    }

    let mask = input.take(1)
    guard mask & ~UInt64(0xf) == 0 else { return nil }
    var waiting: [Int: SoundWaitingStoppedState] = [:]
    for queue in 0..<4 where mask & (UInt64(1) << UInt64(queue)) != 0 {
      let head = input.take(2)
      let count = Int(input.take(2))
      guard count != 0, let position = decoded.queues[queue], !position.broken,
        head < UInt64(layouts[queue].size)
      else { return nil }
      var segments: [Segment] = []
      for _ in 0..<count {
        segments.append(
          Segment(address: input.take(8), length: input.take(8), writable: input.flag()))
      }
      let hasInput = input.flag()
      let retained = hasInput ? input.counted() : nil
      guard input.failed == false,
        let sizes = waitingShape(queue: queue, segments: segments, layout: layouts[queue])
      else { return nil }
      if queue == 1 {
        guard retained == nil else { return nil }
      } else {
        guard let retained, UInt64(retained.count) == sizes.readable else { return nil }
      }
      waiting[queue] = SoundWaitingStoppedState(head: head, segments: segments, input: retained)
    }
    guard input.finished else { return nil }
    return SoundStoppedRecord(
      master: decoded.master, queues: decoded.queues, streams: streamRecords, waiting: waiting)
  }

  private func streamControlCommand(
    _ operation: UInt64, stream: UInt64, record: SoundStreamStoppedState? = nil
  ) -> [UInt8] {
    var command = soundLE32(operation) + soundLE32(stream)
    if operation == 257, let record {
      command += soundLE32(record.buffer) + soundLE32(record.period) + soundLE32(0)
      command.append(UInt8(record.frame / 2))
      command.append(5)  // VIRTIO_SND_PCM_FMT_S16
      command.append(7)  // VIRTIO_SND_PCM_RATE_48000
      command.append(0)
    }
    return command
  }

  /// Recreate the host service's stream resources from device-visible stream
  /// facts. No audio bytes are fabricated: output already consumed by the
  /// service is outside the machine, input not yet produced belongs to the
  /// service, and a retained descriptor head is restored separately below.
  private func restoreHostStreams(_ records: [SoundStreamStoppedState]) -> Bool {
    guard records.count == initialStreams.count else { return false }
    for index in records.indices {
      let record = records[index]
      var stream = initialStreams[index]
      let streamID = stream.id
      var operations: [UInt64] = []
      switch record.state {
      case .idle: break
      case .configured: operations = [257]
      case .prepared: operations = [257, 258]
      case .started: operations = [257, 258, 260]
      case .stopped: operations = [257, 258, 260, 261]
      }
      for operation in operations {
        let command = streamControlCommand(
          operation, stream: streamID, record: operation == 257 ? record : nil)
        let status = stream.control(command, host.audioGranted) {
          operation, buffer, period, channels in
          host.transition(
            stream: streamID, operation: operation, bufferBytes: buffer,
            periodBytes: period, channels: channels)
        }
        guard status == 0x8000 else { return false }
      }
      guard stream.state == record.state, stream.buffer == record.buffer,
        stream.period == record.period, stream.frame == record.frame,
        stream.pending == record.pending
      else { return false }
      streams[index] = stream
    }
    return true
  }

  func stoppedState() -> [UInt8]? {
    encodeStoppedState()
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard streamsAreIdle, pumps.allSatisfy({ $0 == nil }),
      let record = decodeStoppedState(bytes, layouts: queues),
      stoppedMasterMatches(record.master, function: function)
    else { return false }

    transportStateDidChange()
    for (queue, position) in record.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    for (queue, waiting) in record.waiting {
      guard pumps[queue] != nil,
        pumps[queue]?.restoreStoppedWaiting(head: waiting.head, segments: waiting.segments) == true
      else {
        _ = reset()
        return false
      }
      if let input = waiting.input { retainedInputs[queue] = input }
    }
    guard restoreHostStreams(record.streams), setBusMaster(record.master) else {
      _ = reset()
      return false
    }
    return true
  }
}
