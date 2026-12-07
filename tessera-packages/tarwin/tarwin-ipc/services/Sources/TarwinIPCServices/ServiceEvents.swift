import TarwinIPC

/// The transport edge a service uses to publish one event. In a user process
/// this is the direct adapter over LibTessera's `Channel.write`; in kernel
/// tests it is the kernel channel backend. Keeping only the syscall edge
/// transport-dependent lets the event header and its validation be the same
/// production implementation everywhere rather than a second event protocol.
public protocol ServiceEventChannel: ~Copyable {
  /// Write one channel message. The transport's normal channel ownership
  /// rules apply once this operation is entered: on success the handles have
  /// moved to the receiver; failure ownership is exactly the transport's
  /// channel-write contract. The writer never calls this with malformed
  /// counts, so the result is whether the transport accepted the write.
  mutating func writeEvent(
    _ message: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>
  ) -> Bool
}

/// The body encoding edge of one service event. Generated RIDL event
/// encoders implement this directly: write only the event body after the
/// shared header and return the exact counts written. The writer supplies
/// canonical zero final padding whether or not the encoder already finished
/// on that boundary. Nil means the input or output shape was invalid. Entries
/// already placed in `handles` remain the
/// encoder's responsibility until a write is entered, because they have not
/// moved into a channel yet.
public protocol ServiceEventBodyEncoder {
  mutating func encodeEventBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)?
}

/// The outcome of one event publication. `malformedBody` means nothing was
/// offered to the channel; `transportFailed` means a well-formed event was
/// offered and the channel refused it under its ordinary write semantics.
public enum ServiceEventWrite: Equatable, Sendable {
  case written
  case malformedBody
  case transportFailed
}

/// One validated service event. The body slice shares the input message's
/// lifetime; handle validation remains the transport receiver's because the
/// handle array is not part of these bytes.
@safe
public struct ServiceEventMessage {
  public let ordinal: UInt64
  public let version: UInt32
  /// Protocol-defined flag bits above the wire format's transport bits. The
  /// low shape has already been proved to be EVENT and is not repeated here.
  public let flags: UInt32
  public let body: UnsafeRawBufferPointer

  /// Parse exactly one wire event. Nil means too short, nonzero transaction,
  /// RESPONSE or ERROR contamination in the low transport bits, or any other
  /// shape that is not the one-way EVENT form; receivers must not dispatch
  /// such a message by guessing at partial header fields.
  @_semantics("tarwin.context.any")
  public init?(parsing message: UnsafeRawBufferPointer) {
    guard let header = unsafe ServiceWireHeader(parsing: message), header.kind == .event
    else { return nil }
    self.ordinal = header.ordinal
    self.version = header.version
    self.flags = header.flags & ~ServiceWireFormat.definedFlags
    unsafe self.body = unsafe UnsafeRawBufferPointer(
      start: message.baseAddress?.advanced(by: ServiceWireFormat.headerBytes),
      count: message.count - ServiceWireFormat.headerBytes)
  }
}

/// Fixed-storage publication of service events (LibTessera §10.3). Events
/// are one-way channel messages, not replies: their transaction is zero and
/// the EVENT bit is set while RESPONSE and ERROR are clear. Generated service
/// code should not repeat that header logic in every encoder; it supplies
/// only the body bytes and handles, and this writer owns the identity of the
/// event on the wire.
public enum ServiceEventWriter {

  /// Encode and write one event through `channel`. `message` is caller-pinned
  /// storage no larger than one channel message and `handles` caller-pinned
  /// handle storage no larger than one channel handle array. `protocolFlags`
  /// carries only the protocol-defined bits above the wire format's transport
  /// bits; setting a low bit is malformed because event routing is never
  /// method data. The event body starts immediately after the 24-byte header
  /// and must fit in the same buffer. No heap allocation or retained storage
  /// is involved.
  ///
  /// Counts returned by the encoder are treated as untrusted evidence: a
  /// negative or out-of-capacity count refuses publication before any channel
  /// operation, so a malformed generated encoder cannot put a truncated or
  /// overlong event on the wire. In that case no handles have been moved;
  /// closing or retaining them remains the service implementation's ordinary
  /// ownership decision. Once a well-formed event reaches the transport, the
  /// channel's write ownership rules apply exactly.
  @_semantics("tarwin.context.any")
  public static func write<Channel: ServiceEventChannel & ~Copyable, Encoder: ServiceEventBodyEncoder>(
    channel: inout Channel,
    ordinal: UInt64,
    version: UInt32,
    protocolFlags: UInt32 = 0,
    encoder: inout Encoder,
    message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceEventWrite {
    precondition(message.count >= 24 && message.count <= 65_536)
    precondition(handles.count <= 64)

    guard protocolFlags & ServiceWireFormat.definedFlags == 0 else { return .malformedBody }
    let header = ServiceWireHeader(
      transaction: 0, ordinal: ordinal,
      flags: ServiceWireFormat.eventFlag | protocolFlags, version: version)
    precondition(unsafe header.write(into: message))

    let bodyCapacity = message.count - 24
    guard let encoded = unsafe encoder.encodeEventBody(
      into: UnsafeMutableRawBufferPointer(
        start: message.baseAddress?.advanced(by: 24), count: bodyCapacity),
      handles: handles)
    else { return .malformedBody }
    guard encoded.bytes >= 0, encoded.bytes <= bodyCapacity,
      encoded.handles >= 0, encoded.handles <= handles.count,
      let padding = ServiceWireFormat.padding(before: encoded.bytes, alignment: 8),
      encoded.bytes + padding <= bodyCapacity
    else { return .malformedBody }
    // A one-way event is a whole wire message too: pad its final block once
    // here so every generated event encoder has the same canonical spelling.
    for index in encoded.bytes..<(encoded.bytes + padding) {
      unsafe message[24 + index] = 0
    }

    let byteCount = 24 + encoded.bytes + padding
    let written = unsafe channel.writeEvent(
      UnsafeRawBufferPointer(start: message.baseAddress, count: byteCount),
      handles: UnsafeBufferPointer(start: handles.baseAddress, count: encoded.handles))
    return written ? .written : .transportFailed
  }
}
