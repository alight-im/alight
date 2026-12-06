import TarwinIPC

/// How one fused `Service.reply` ended for a service loop. This is the
/// transport shape of IP-082, independent of whether the transport is
/// LibTessera in a user process or the kernel service context in a test:
/// the reply and the wait for the next request are one operation.
public enum ServiceLoopNext {
  /// The reply was accepted and the next request is in the same buffers.
  case request(transaction: UInt64, bytes: Int, handles: Int)
  /// The reply was accepted, but no next request arrived in the fused wait.
  /// The loop falls back to a plain receive, so a transport without the
  /// scheduler's fused operation is correct though slower.
  case replied
  /// Nothing was replied. The loop ends because its channel or transport is
  /// no longer a service endpoint it can use.
  case failed
}

/// The channel a production service loop runs on. `message` is both the
/// response buffer and the next-request buffer, exactly as the waiting form
/// of `Service.reply` defines; `handles` likewise carries response handles
/// into the operation and receives the next request's handles from it.
///
/// A user-space implementation of this protocol is the direct adapter over
/// LibTessera's `Service.receive` and waiting `Service.reply`. The loop is
/// transport-independent only so that the same production ordering runs in
/// kernel-context tests; it is not a second service protocol.
public protocol ServiceLoopChannel: ~Copyable {
  /// `Service.receive` on the service end. Nil ends the loop without a
  /// request (peer death, cancellation or transport failure).
  mutating func receive(
    into message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (transaction: UInt64, bytes: Int, handles: Int)?

  /// `Service.reply` in its waiting form. `responseBytes` and
  /// `responseHandles` are the counts of the reply already written at the
  /// starts of `message` and `handles`; the capacities of both buffers are
  /// the receive capacities of the same operation.
  mutating func replyAndReceive(
    transaction: UInt64,
    message: UnsafeMutableRawBufferPointer,
    responseBytes: Int,
    responseHandles: Int,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopNext

  /// Close handles of a request the service did not dispatch. Handles are
  /// moved to the receiver by the channel even when the message carrying
  /// them is malformed; silently keeping them leaks capabilities and table
  /// entries, while dispatching them would execute a message the service did
  /// not understand.
  mutating func closeUndispatchedHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int)
}

/// The answer a service method produces. The loop owns the wire header and
/// error encoding; method implementations own only their body and handles.
public enum ServiceLoopAnswer {
  /// Reply successfully with this many body bytes after the 24-byte header
  /// and this many handles at the start of the response-handle buffer.
  case reply(bodyBytes: Int, handles: Int)
  /// Reply with exactly one 16-byte Error body. The response keeps the
  /// request's transaction, ordinal and protocol version and has RESPONSE
  /// and ERROR set. An error answer carries no handles, as the wire contract
  /// requires; a handler must consume or close any response handles it does
  /// not answer with before returning this case.
  case error(ServiceWireError)
}

/// A service implementation reached by `ServiceLoop`. The ordinal and
/// version are the validated request header's fields. `requestBody` is the
/// request after its 24-byte header; `responseBody` is the writable body
/// area after the same buffer's header. Because the waiting form reuses one
/// buffer, implementations parse all needed request input before writing
/// response bytes. Handles already delivered to the server are owned by the
/// implementation from this point: it must move them into whatever it
/// services or close the ones it does not keep.
public protocol ServiceLoopHandler {
  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer
}

/// Exact counters of one loop's lifetime. They are operational evidence for
/// a service, not a log format: a counter increases only for the edge it
/// names, so malformed input and transport failure cannot be hidden inside
/// the count of served requests.
public struct ServiceLoopReport: Equatable, Sendable {
  public var received: UInt64 = 0
  public var replies: UInt64 = 0
  public var errors: UInt64 = 0
  public var malformed: UInt64 = 0
  public var fusedReplies: UInt64 = 0
  public var fallbackReceives: UInt64 = 0
  public var transportFailures: UInt64 = 0

  public init() {}
}

@inline(__always)
private func serviceLoopUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= unsafe UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

@inline(__always)
private func serviceLoopUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  unsafe UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

@inline(__always)
private func serviceLoopPutUInt64(
  _ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for index in 0..<8 { unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
}

@inline(__always)
private func serviceLoopPutUInt32(
  _ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for index in 0..<4 { unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
}

@inline(__always)
private func serviceLoopPutUInt16(
  _ value: UInt16, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
) {
  unsafe bytes[offset] = UInt8(truncatingIfNeeded: value)
  unsafe bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
}

/// The production request loop for services implemented over a synchronous
/// channel (Tarwin §16.4 rules 1, 2 and 5). It is deliberately small and
/// fixed-storage: validate the Tessera wire header, dispatch the body to the
/// service implementation, publish exactly one well-formed response header,
/// and use the fused reply-and-receive operation whenever the transport has
/// it. A malformed undispatched message never becomes a method invocation;
/// its handles are closed through the transport because receipt moved them
/// to this server.
///
/// The handler owns method dispatch. Generated RIDL servers are expected to
/// conform to `ServiceLoopHandler` directly, so this loop adds no ordinal
/// table, allocation or second encoding layer above the generated decoder.
public enum ServiceLoop {

  /// Write the 24-byte response header. The ordinal and version are copied
  /// from the request, the transaction exactly matches it, and bit 0 is the
  /// RESPONSE flag. ERROR replies additionally set bit 1.
  // Invariant: `message` has at least 24 bytes, proved by the caller before
  // dispatch; the header write is fixed-width and cannot fail.
  private static func writeHeader(
    into message: UnsafeMutableRawBufferPointer,
    transaction: UInt64, ordinal: UInt64, version: UInt32, error: Bool
  ) {
    unsafe serviceLoopPutUInt64(transaction, into: message, at: 0)
    unsafe serviceLoopPutUInt64(ordinal, into: message, at: 8)
    unsafe serviceLoopPutUInt32(error ? 3 : 1, into: message, at: 16)
    unsafe serviceLoopPutUInt32(version, into: message, at: 20)
  }

  /// Encode the strict one-error response body of LibTessera §10.3.
  // Invariant: `message` has at least 40 bytes; checked by the caller.
  private static func writeError(
    _ error: ServiceWireError,
    into message: UnsafeMutableRawBufferPointer,
    transaction: UInt64, ordinal: UInt64, version: UInt32
  ) {
    unsafe writeHeader(into: message, transaction: transaction, ordinal: ordinal, version: version, error: true)
    unsafe serviceLoopPutUInt32(error.code, into: message, at: 24)
    unsafe serviceLoopPutUInt16(error.subsystem, into: message, at: 28)
    unsafe serviceLoopPutUInt16(error.flags, into: message, at: 30)
    unsafe serviceLoopPutUInt64(error.detail, into: message, at: 32)
  }

  /// Run a service until its channel stops yielding requests. `message` is
  /// caller-pinned storage of at least 40 bytes — the largest fixed response
  /// shape, a header plus one structured error — and at most the channel's
  /// 65,536-byte message limit; `handles` is caller-pinned response/request
  /// handle storage. Both survive the whole loop and are never allocated or
  /// retained by it.
  ///
  /// Every valid request is answered exactly once unless the transport
  /// itself fails first. A request whose transport evidence and header do not
  /// form one request (too short, transaction zero or mismatched, or
  /// RESPONSE/ERROR/EVENT already set) is not sent to the implementation and
  /// cannot be answered because its transaction and protocol identity are not
  /// trustworthy; its delivered handles are closed and the loop continues
  /// with the next message.
  @_semantics("tarwin.context.any")
  public static func run<Channel: ServiceLoopChannel & ~Copyable, Handler: ServiceLoopHandler>(
    channel: inout Channel,
    handler: inout Handler,
    message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopReport {
    precondition(message.count >= 40 && message.count <= 65_536)
    precondition(handles.count <= 64)

    var report = ServiceLoopReport()
    var pending: (transaction: UInt64, bytes: Int, handles: Int)?
    if let first = unsafe channel.receive(into: message, handles: handles) {
      pending = first
    } else {
      return report
    }

    while let request = pending {
      report.received &+= 1
      // The transport's counts and transaction are evidence about the bytes
      // it actually delivered. They are not part of the request's wire
      // identity until they agree with the header; trusting either half by
      // itself would let a mismatched transport or malformed sender execute
      // one transaction while the reply names another.
      guard request.bytes >= 0, request.bytes <= message.count,
        request.handles >= 0, request.handles <= handles.count
      else {
        report.malformed &+= 1
        let closable = max(0, min(request.handles, handles.count))
        unsafe channel.closeUndispatchedHandles(handles, count: closable)
        guard let next = unsafe channel.receive(into: message, handles: handles) else {
          return report
        }
        pending = next
        continue
      }
      let byteCount = request.bytes
      let requestBytes = unsafe UnsafeRawBufferPointer(start: message.baseAddress, count: byteCount)
      guard byteCount >= 24 else {
        report.malformed &+= 1
        unsafe channel.closeUndispatchedHandles(handles, count: request.handles)
        guard let next = unsafe channel.receive(into: message, handles: handles) else {
          return report
        }
        pending = next
        continue
      }

      let wireTransaction = unsafe serviceLoopUInt64(requestBytes, at: 0)
      let transaction = request.transaction
      let ordinal = unsafe serviceLoopUInt64(requestBytes, at: 8)
      let flags = unsafe serviceLoopUInt32(requestBytes, at: 16)
      let version = unsafe serviceLoopUInt32(requestBytes, at: 20)
      guard transaction != 0, wireTransaction == transaction, flags & 7 == 0 else {
        report.malformed &+= 1
        unsafe channel.closeUndispatchedHandles(handles, count: request.handles)
        guard let next = unsafe channel.receive(into: message, handles: handles) else {
          return report
        }
        pending = next
        continue
      }

      let bodyCapacity = message.count - 24
      let answer = unsafe handler.handle(
        ordinal: ordinal,
        version: version,
        requestBody: UnsafeRawBufferPointer(
          start: message.baseAddress?.advanced(by: 24), count: byteCount - 24),
        requestHandles: UnsafeBufferPointer(start: handles.baseAddress, count: request.handles),
        responseBody: UnsafeMutableRawBufferPointer(
          start: message.baseAddress?.advanced(by: 24), count: bodyCapacity),
        responseHandles: handles)

      let responseBytes: Int
      let responseHandles: Int
      switch answer {
      case .reply(let bodyBytes, let handleCount):
        guard bodyBytes >= 0, bodyBytes <= bodyCapacity,
          handleCount >= 0, handleCount <= handles.count
        else {
          // A service implementation that violates its own answer contract
          // cannot be allowed to publish a malformed response. Unsupported is
          // the exact service-visible refusal, while the report's error edge
          // makes the defect visible operationally.
          unsafe writeError(
            ServiceWireError(code: 10, subsystem: 0, flags: 0, detail: 0),
            into: message, transaction: transaction, ordinal: ordinal, version: version)
          responseBytes = 40
          responseHandles = 0
          report.errors &+= 1
          break
        }
        unsafe writeHeader(
          into: message, transaction: transaction, ordinal: ordinal, version: version,
          error: false)
        responseBytes = 24 + bodyBytes
        responseHandles = handleCount
      case .error(let error):
        // A handler's error is untrusted wire data like its byte count. A
        // malformed structured error cannot be published merely because it
        // fits the 16-byte body: clients and Channel.call's completion
        // mapping rely on exact ownership, flags and detail shape. Report
        // the implementation defect as the exact service-visible refusal
        // instead, without inventing a second error channel.
        let exact = error.isWireExact
          ? error
          : ServiceWireError(code: 10, subsystem: 0, flags: 0, detail: 0)
        unsafe writeError(
          exact, into: message, transaction: transaction, ordinal: ordinal,
          version: version)
        responseBytes = 40
        responseHandles = 0
        report.errors &+= 1
      }

      switch unsafe channel.replyAndReceive(
        transaction: transaction,
        message: message,
        responseBytes: responseBytes,
        responseHandles: responseHandles,
        handles: handles)
      {
      case .request(let nextTransaction, let nextBytes, let nextHandles):
        report.replies &+= 1
        report.fusedReplies &+= 1
        pending = (nextTransaction, nextBytes, nextHandles)
      case .replied:
        report.replies &+= 1
        report.fallbackReceives &+= 1
        guard let next = unsafe channel.receive(into: message, handles: handles) else {
          return report
        }
        pending = next
      case .failed:
        report.transportFailures &+= 1
        return report
      }
    }
    return report
  }
}
