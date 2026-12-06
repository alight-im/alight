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
/// shared header and return the exact counts written. Nil means the input or
/// output shape was invalid. Entries already placed in `handles` remain the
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

@inline(__always)
private func serviceEventPutUInt64(
  _ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for index in 0..<8 {
    unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

@inline(__always)
private func serviceEventPutUInt32(
  _ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for index in 0..<4 {
    unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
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
  /// handle storage no larger than one channel handle array. The event body
  /// starts immediately after the 24-byte header and must fit in the same
  /// buffer. No heap allocation or retained storage is involved.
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
    encoder: inout Encoder,
    message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceEventWrite {
    precondition(message.count >= 24 && message.count <= 65_536)
    precondition(handles.count <= 64)

    unsafe serviceEventPutUInt64(0, into: message, at: 0)
    unsafe serviceEventPutUInt64(ordinal, into: message, at: 8)
    unsafe serviceEventPutUInt32(4, into: message, at: 16)
    unsafe serviceEventPutUInt32(version, into: message, at: 20)

    let bodyCapacity = message.count - 24
    guard let encoded = unsafe encoder.encodeEventBody(
      into: UnsafeMutableRawBufferPointer(
        start: message.baseAddress?.advanced(by: 24), count: bodyCapacity),
      handles: handles)
    else { return .malformedBody }
    guard encoded.bytes >= 0, encoded.bytes <= bodyCapacity,
      encoded.handles >= 0, encoded.handles <= handles.count
    else { return .malformedBody }

    let byteCount = 24 + encoded.bytes
    let written = unsafe channel.writeEvent(
      UnsafeRawBufferPointer(start: message.baseAddress, count: byteCount),
      handles: UnsafeBufferPointer(start: handles.baseAddress, count: encoded.handles))
    return written ? .written : .transportFailed
  }
}
