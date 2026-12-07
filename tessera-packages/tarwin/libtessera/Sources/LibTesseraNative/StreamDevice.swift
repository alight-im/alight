import LibTesseraTarwin
import TarwinABI

// Tarwin.md section 31, row "Device streams": a stream is a ring the kernel
// mediates between the service or driver producing it and its client. The
// client's calls are LibTessera.md section 16 (`Streams.swift`). The other
// end has a handle of its own and five train-private calls (EX-156 to
// EX-161, the bank at 0x10300). A system call is accepted only from
// LibTessera's code (section 10.1), so the entries the Devices service or a
// driver's runtime makes on its end are here, like the device bank's
// (`DeviceKit.swift`). The word layouts are the kernel provider's
// (`TarwinStreamKernel.StreamDeviceCalls`) and change with it (section 33
// rule 2).

/// LibTessera.md section 16.2.
public struct StreamState: RawRepresentable, Equatable, Hashable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let configured = StreamState(rawValue: 0)
  public static let running = StreamState(rawValue: 1)
  public static let stopped = StreamState(rawValue: 2)
  public static let error = StreamState(rawValue: 3)
}

/// `Object.info` of a stream (topic Stream, version 1, 64 bytes), from
/// either end.
public struct StreamInfo: Equatable, Sendable {
  public var state: StreamState
  /// Nanoseconds from the enqueue of the last delivered slot to its
  /// completion, as the kernel measured it.
  public var latency: UInt64
  public var dropped, delivered, underruns: UInt64
  /// The class code as the kernel reports it; `DeviceClass(rawValue:)` names it.
  public var deviceClass: UInt32
  public var deviceId: UInt64
  public var bufferCount, bufferSize: UInt32
  public static let byteCount = 64
  public static let topic = ObjectType.stream.rawValue
  public init(wire b: UnsafeRawBufferPointer) {
    state = StreamState(rawValue: Wire.u32(b, 0))
    latency = Wire.u64(b, 8)
    dropped = Wire.u64(b, 16)
    delivered = Wire.u64(b, 24)
    underruns = Wire.u64(b, 32)
    deviceClass = Wire.u32(b, 40)
    deviceId = Wire.u64(b, 48)
    bufferCount = Wire.u32(b, 56)
    bufferSize = Wire.u32(b, 60)
  }

  /// Strictly decode a complete version-1 object record. The lifecycle
  /// enumeration is closed for this version even though `StreamState` remains
  /// raw-representable for additive completion payloads.
  public init?(strictWire b: UnsafeRawBufferPointer) {
    guard b.count == Self.byteCount else { return nil }
    self.init(wire: b)
    guard state.rawValue <= StreamState.error.rawValue else { return nil }
  }
}

extension StreamDescriptor {
  /// Nil when the class is none LibTessera names.
  init?(wire b: UnsafeRawBufferPointer) {
    guard let deviceClass = DeviceClass(rawValue: Wire.u32(b, 0)) else { return nil }
    self.init(
      deviceClass: deviceClass, deviceId: Wire.u64(b, 8), bufferCount: Wire.u32(b, 16),
      bufferSize: Wire.u32(b, 20))
    flags = StreamFlags(rawValue: Wire.u32(b, 24))
    format = StreamFormat(
      rawWords: (
        Wire.u64(b, 32), Wire.u64(b, 40), Wire.u64(b, 48), Wire.u64(b, 56), Wire.u64(b, 64),
        Wire.u64(b, 72), Wire.u64(b, 80), Wire.u64(b, 88)
      ))
  }
}

extension Completion {
  /// The slot a `Stream.enqueue` completion returns. A failed completion
  /// (`Cancelled`, `Overrun`, `Underrun`, `DeviceLost`) still returns its
  /// slot; the kernel carries its index in the error's detail (EX-158).
  public var streamSlot: UInt32 {
    let failed = UInt32(truncatingIfNeeded: UInt64(littleEndian: words.1)) != 0
    return UInt32(truncatingIfNeeded: failed ? UInt64(littleEndian: words.2) : result0)
  }

  /// The packet a successful `Stream.enqueue` completion describes: the
  /// actual timestamp, and the length and flags the device reported.
  public var streamPacket: StreamPacket {
    StreamPacket(
      timestamp: result1, length: UInt32(truncatingIfNeeded: aux),
      flags: StreamPacketFlags(rawValue: UInt32(truncatingIfNeeded: aux >> 32)))
  }
}

/// What `Stream.next` hands the device end (EX-157).
public enum StreamDeviceEvent: Sendable {
  /// Slot `index` passed into the device's hands with the client's packet;
  /// it goes back with `streamComplete`.
  case slot(index: UInt32, packet: StreamPacket)
  /// The client started or stopped the stream.
  case state(StreamState)
  /// The client asked for a flush: return what is held.
  case flush
  /// The client asked for this ring and format; answer with
  /// `streamConfigure` or `streamRefuse`.
  case reconfigure(StreamDescriptor)

  static let byteCount = 112

  /// Nil for a record of a kind or with a class this library does not know.
  init?(wire b: UnsafeRawBufferPointer) {
    let payload = UnsafeRawBufferPointer(rebasing: b[16..<Self.byteCount])
    switch Wire.u32(b, 0) {
    case 1:
      self = .slot(
        index: Wire.u32(b, 4),
        packet: StreamPacket(
          timestamp: Wire.u64(payload, 0), length: Wire.u32(payload, 8),
          flags: StreamPacketFlags(rawValue: Wire.u32(payload, 12)), sequence: Wire.u64(payload, 16)))
    case 2: self = .state(StreamState(rawValue: Wire.u32(payload, 0)))
    case 4: self = .flush
    case 5:
      guard let descriptor = StreamDescriptor(wire: payload) else { return nil }
      self = .reconfigure(descriptor)
    default: return nil
    }
  }
}

/// How the device returns a slot (EX-159).
public enum StreamSlotStatus: UInt64, Sendable {
  /// The buffer was filled or played.
  case delivered = 0
  /// Input was lost before this buffer.
  case overrun = 73
  /// Output ran dry before this buffer.
  case underrun = 74
}

/// The two ends of a new stream.
public struct StreamEnds: Equatable, Sendable {
  /// The producer's end: `streamNext`, `streamComplete`, `streamLost`,
  /// `streamConfigure`.
  public var device: Handle
  /// The end to hand to the client: the `Stream` of LibTessera.md section 16.
  public var client: Handle
  public init(device: Handle, client: Handle) {
    self.device = device
    self.client = client
  }
}

extension LibTessera {
  /// `Object.info` of a stream, from either end. The complete fixed version-1
  /// record is required; a shorter kernel answer is never decoded as if its
  /// zero-filled prefix were live stream accounting.
  public mutating func streamInfo(_ stream: Handle) throws(TesseraError) -> StreamInfo {
    try objectRecord(stream, topic: StreamInfo.topic, byteCount: StreamInfo.byteCount) {
      (bytes) throws(TesseraError) in
      guard let info = StreamInfo(strictWire: bytes) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }

  /// `Stream.create`: a stream over the caller's Memory objects, one per
  /// ring slot in slot order. The kernel takes its own references; the
  /// caller's handles stay the caller's.
  public mutating func streamCreate(
    _ descriptor: StreamDescriptor, buffers: UnsafeBufferPointer<Handle>
  ) throws(TesseraError) -> StreamEnds {
    // The kernel reads `bufferCount` names from the address it is given.
    try descriptor.validateRingShape()
    guard buffers.count == Int(descriptor.bufferCount) else { throw TesseraError(.invalidArgument) }
    return try withRecord(StreamDescriptor.byteCount) { (bytes) throws(TesseraError) in
      descriptor.encode(into: bytes)
      let result = try call(
        TarwinCall.streamCreate, address(bytes.baseAddress), address(buffers.baseAddress))
      return StreamEnds(device: Handle(raw: result.first), client: Handle(raw: result.second))
    }
  }

  /// `Stream.next`: the next event of the device end, or nil when there is
  /// none; wait for `readable` on the end. `PeerClosed` once the client's
  /// end is gone and nothing is left.
  public mutating func streamNext(_ stream: Handle) throws(TesseraError) -> StreamDeviceEvent? {
    try withRecord(StreamDeviceEvent.byteCount) { (bytes) throws(TesseraError) in
      guard try call(TarwinCall.streamNext, stream.raw, address(bytes.baseAddress)).first != 0
      else { return nil }
      // The event has left the stream; one this library cannot name must
      // not look like an empty stream.
      guard let event = StreamDeviceEvent(wire: UnsafeRawBufferPointer(bytes)) else {
        throw TesseraError(.internal, subsystem: .kernel)
      }
      return event
    }
  }

  /// `Stream.complete`: the device returns a slot it holds; the client's
  /// `Stream.enqueue` completes with `packet`.
  public mutating func streamComplete(
    _ stream: Handle, index: UInt32, packet: StreamPacket, status: StreamSlotStatus = .delivered
  ) throws(TesseraError) {
    guard packet.hasValidFlags else { throw TesseraError(.invalidArgument) }
    try withRecord(StreamPacket.byteCount) { (bytes) throws(TesseraError) in
      Wire.put(packet.timestamp, bytes, 0)
      Wire.put(packet.length, bytes, 8)
      Wire.put(packet.flags.rawValue, bytes, 12)
      Wire.put(packet.sequence, bytes, 16)
      _ = try call(
        TarwinCall.streamComplete, stream.raw, UInt64(index), address(bytes.baseAddress),
        status.rawValue)
    }
  }

  /// `Stream.lost`: the device reports `count` buffers it could not take or
  /// deliver; the client's end raises `overrun` until a completion carries
  /// it. With `requeue` the slots the device held are enqueued again in
  /// their order, for a restarted driver (Tarwin.md section 19.6); that is
  /// a gap too, and the client is told the same way.
  public mutating func streamLost(_ stream: Handle, count: UInt64, requeue: Bool = false)
    throws(TesseraError)
  {
    guard count != 0 || requeue else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.streamLost, stream.raw, count, requeue ? 1 : 0)
  }

  /// `Stream.configure`, accepting: the stream takes `descriptor` and a new
  /// ring, and the client's `Stream.reconfigure` completes.
  public mutating func streamConfigure(
    _ stream: Handle, descriptor: StreamDescriptor, buffers: UnsafeBufferPointer<Handle>
  ) throws(TesseraError) {
    try descriptor.validateRingShape()
    guard buffers.count == Int(descriptor.bufferCount) else { throw TesseraError(.invalidArgument) }
    try withRecord(StreamDescriptor.byteCount) { (bytes) throws(TesseraError) in
      descriptor.encode(into: bytes)
      _ = try call(
        TarwinCall.streamConfigure, stream.raw, address(bytes.baseAddress),
        address(buffers.baseAddress), 0)
    }
  }

  /// `Stream.configure`, refusing: the client's `Stream.reconfigure` fails
  /// with `error` and the stream keeps its ring.
  public mutating func streamRefuse(_ stream: Handle, error: ErrorCode) throws(TesseraError) {
    guard error != .ok else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.streamConfigure, stream.raw, 0, 0, UInt64(error.rawValue))
  }
}
