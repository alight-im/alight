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
        features: (1 << 32) | VirtioPCITransportFeature.indirectAndEventIndex,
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
  private static func shape(_ segments: [Segment]) -> (readable: UInt64, writable: UInt64)? {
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

  // Host-audio stream state is not part of a queue record. While every stream
  // is still idle the host owns no stream resource, so the transport queues
  // are the whole device model state; once a control transition committed,
  // snapshotting only tvmm's half would detach it from the host service's half.
  private var streamsAreIdle: Bool {
    guard retainedInputs.isEmpty else { return false }
    return streams.allSatisfy {
      $0.state == .idle && $0.period == 0 && $0.buffer == 0 && $0.frame == 0 && $0.pending == 0
    }
  }

  func stoppedState() -> [UInt8]? {
    guard streamsAreIdle, stoppedMasterMatches(master, function: function) else { return nil }
    return encodeQueues(pumps, master: master)
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard streamsAreIdle, pumps.allSatisfy({ $0 == nil }),
      let decoded = decodeQueues(bytes, count: 4, layouts: queues),
      stoppedMasterMatches(decoded.master, function: function)
    else { return false }
    transportStateDidChange()
    for (queue, position) in decoded.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    return setBusMaster(decoded.master)
  }
}
