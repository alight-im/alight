import TarwinIPC

/// What the channel transport reports when an event receiver asks for one
/// message. `empty` is the ordinary nonblocking `Channel.read` outcome;
/// `failed` means the transport itself refused or failed the read. Counts in
/// `.message` are transport evidence and are validated before use.
public enum ServiceEventTransportRead: Equatable {
  case message(bytes: Int, handles: Int)
  case empty
  case failed
}

/// The event-reading edge a client-side service pump uses. A user-process
/// implementation is the transport half of LibTessera's channel pump plus
/// that process's handle-close operation: the pump consumes ordered channel
/// input, routes replies and ordinary messages to their own consumers, and
/// offers this runtime only a message it has consumed as an event. `empty`
/// therefore means no routed event is currently available, never that the
/// pump discarded a reply merely because it was not interesting to this
/// reader. As with the writer edge, keeping only this syscall and
/// demultiplexing boundary transport-dependent makes event validation and
/// ownership cleanup the same production code in every environment.
public protocol ServiceEventReadChannel: ~Copyable {
  /// Read one event candidate into caller-pinned storage. Handles that the
  /// channel moves into the receiver are written as names into `handles` and
  /// are owned by this process from that point, even when the message is
  /// malformed. The transport never retains the buffers, and it never silently
  /// discards a non-event merely because it is not interesting to this reader.
  mutating func readEvent(
    into message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceEventTransportRead

  /// Close handles the runtime cannot hand to generated event decoding.
  /// Handles attached to malformed, unknown or rejected events must neither
  /// leak nor be dispatched as though their meaning were understood.
  mutating func closeUndispatchedEventHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int)
}

/// The generated-client edge for one validated event. The implementation is
/// normally generated from the Kira protocol declaration: it switches on the
/// ordinal, decodes the body with the wire-format reader and consumes any
/// handles belonging to the event.
///
/// Ownership is deliberately all-or-nothing at this boundary. Returning true
/// means the dispatcher consumed the event and took ownership of the whole
/// handle prefix, even if its schema-driven decode immediately closes handles
/// the event does not semantically keep; returning false means it consumed
/// none of the handle array, allowing the runtime to close the whole prefix
/// exactly once. A generated decoder that discovers malformed body fields
/// after taking handles must close those handles itself before returning true
/// for a consumed event or leave every handle untouched and return false.
public protocol ServiceEventDispatcher {
  /// Consume or reject one wire-validated event. `event.body` is the padded
  /// body slice of the message and `handles` exactly the handle prefix that
  /// arrived with it. Neither escapes the call.
  mutating func dispatchEvent(
    _ event: ServiceEventMessage,
    handles: UnsafeBufferPointer<UInt64>
  ) -> Bool
}

/// The result of one event-receive step. A dispatched outcome repeats only
/// routing metadata and counts; the typed body and handles were already
/// handed to the generated dispatcher. `rejected` means the event was well
/// formed but no dispatcher consumed it, so its handles were closed.
public enum ServiceEventReception: Equatable {
  case dispatched(
    ordinal: UInt64, version: UInt32, flags: UInt32, bodyBytes: Int, handles: Int)
  case rejected(ordinal: UInt64)
  case empty
  case transportFailed
  case malformedTransport
  case malformedEvent
}

/// Exact counters of one bounded event-drain pass. The pass itself performs
/// no allocation and keeps no history; the counters are the service's
/// operational evidence of what the consumed messages were.
public struct ServiceEventDrainReport: Equatable, Sendable {
  /// Events accepted by generated dispatch.
  public var dispatched = 0
  /// Wire-valid events no dispatcher consumed. Their handles were closed.
  public var rejected = 0
  /// Consumed messages whose transport shape was not one event. Their
  /// handles were closed and the drain continued with the next message.
  public var malformed = 0
  /// Whether the pass stopped because no routed event was available rather
  /// than because it reached its message limit or hit transport failure.
  public var reachedEmpty = false
  /// Whether malformed transport evidence or a transport failure ended the
  /// pass before empty. A pump can use this edge to degrade the channel
  /// rather than treating silence and corruption as the same state.
  public var transportFailed = false

  public init() {}
}

/// Fixed-storage client-side receiver for service events (LibTessera §10.3).
///
/// `ServiceEventWriter` proves the publication shape; this reader proves the
/// matching receive shape before generated decoding may consume it. It
/// validates transport counts, the fixed 24-byte header, transaction zero,
/// EVENT-only low transport bits and the final 8-byte block boundary. It then
/// dispatches the ordinal synchronously. Handles attached to malformed,
/// unknown or rejected events are closed through the transport rather than
/// leaking or becoming accidental client state. No heap allocation or message
/// history is involved; one invocation costs one channel read plus the
/// generated decode it invokes.
public enum ServiceEventReader {

  private static func closeHandles<Channel: ServiceEventReadChannel & ~Copyable>(
    channel: inout Channel,
    handles: UnsafeMutableBufferPointer<UInt64>,
    count: Int
  ) {
    let closable = max(0, min(count, handles.count))
    if closable != 0 {
      unsafe channel.closeUndispatchedEventHandles(handles, count: closable)
    }
  }

  /// Read, validate and dispatch at most one event. `message` is caller-pinned
  /// message storage no larger than one channel message and `handles` the
  /// matching fixed handle storage. The buffers may be reused immediately when
  /// this returns: generated decoding is synchronous and nothing is retained.
  @_semantics("tarwin.context.any")
  public static func receive<
    Channel: ServiceEventReadChannel & ~Copyable,
    Dispatcher: ServiceEventDispatcher
  >(
    channel: inout Channel,
    dispatcher: inout Dispatcher,
    message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceEventReception {
    precondition(message.count >= ServiceWireFormat.headerBytes && message.count <= 65_536)
    precondition(handles.count <= 64)

    let read = unsafe channel.readEvent(into: message, handles: handles)
    switch read {
    case .empty: return .empty
    case .failed: return .transportFailed
    case .message(let byteCount, let handleCount):
      guard byteCount >= 0, byteCount <= message.count,
        handleCount >= 0, handleCount <= handles.count
      else {
        unsafe closeHandles(channel: &channel, handles: handles, count: handleCount)
        return .malformedTransport
      }
      guard byteCount >= ServiceWireFormat.headerBytes,
        (byteCount - ServiceWireFormat.headerBytes) & 7 == 0
      else {
        unsafe closeHandles(channel: &channel, handles: handles, count: handleCount)
        return .malformedEvent
      }

      let wire = unsafe UnsafeRawBufferPointer(start: message.baseAddress, count: byteCount)
      guard let event = unsafe ServiceEventMessage(parsing: wire) else {
        unsafe closeHandles(channel: &channel, handles: handles, count: handleCount)
        return .malformedEvent
      }
      let eventHandles = unsafe UnsafeBufferPointer(
        start: handles.baseAddress, count: handleCount)
      if unsafe dispatcher.dispatchEvent(event, handles: eventHandles) {
        return .dispatched(
          ordinal: event.ordinal, version: event.version, flags: event.flags,
          bodyBytes: byteCount - ServiceWireFormat.headerBytes, handles: handleCount)
      }
      unsafe closeHandles(channel: &channel, handles: handles, count: handleCount)
      return .rejected(ordinal: event.ordinal)
    }
  }

  /// Drain at most `limit` routed event candidates, reusing the same
  /// caller-pinned storage for each one. This is the receive half of a
  /// client pump's wake: one pump activation consumes the events already
  /// routed to it without an unbounded loop that a continuously refilled
  /// channel could keep alive forever. `limit` is therefore mandatory and
  /// must be positive; a full pass answers with `reachedEmpty == false`,
  /// letting the pump schedule another bounded pass rather than guessing
  /// whether input remains.
  ///
  /// Malformed consumed events do not stop the pass: their handles have
  /// already been closed and the next ordered message may be a valid event.
  /// Transport failure and impossible transport counts do stop it, because
  /// the transport has not proved ordinary ordered consumption. Every
  /// invocation costs at most `limit` independent channel reads and never
  /// scans or allocates event history.
  @_semantics("tarwin.context.any")
  public static func drain<
    Channel: ServiceEventReadChannel & ~Copyable,
    Dispatcher: ServiceEventDispatcher
  >(
    channel: inout Channel,
    dispatcher: inout Dispatcher,
    message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>,
    limit: Int
  ) -> ServiceEventDrainReport {
    precondition(limit > 0)
    var report = ServiceEventDrainReport()
    for _ in 0..<limit {
      switch unsafe receive(
        channel: &channel, dispatcher: &dispatcher, message: message, handles: handles)
      {
      case .dispatched:
        report.dispatched += 1
      case .rejected:
        report.rejected += 1
      case .malformedEvent:
        report.malformed += 1
      case .empty:
        report.reachedEmpty = true
        return report
      case .transportFailed, .malformedTransport:
        report.transportFailed = true
        return report
      }
    }
    return report
  }
}
