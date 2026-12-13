import TarwinIPC

/// What the blocking channel transport reports for one entered call.
///
/// A user-space implementation of this protocol is the direct adapter over
/// LibTessera's blocking `Channel.call`. `response` means the transport
/// copied a response into the supplied buffers; `serviceError` means the
/// kernel already recognized an exact error reply and copied its structured
/// error into the completion rather than copying response body bytes;
/// `failure` means the call itself ended without a usable response. The
/// structured value is transport evidence in all three cases: this package
/// validates exactness before exposing either error edge, and validates the
/// transaction-bearing request image for every entered call.
public enum ServiceClientTransportOutcome: Equatable {
  case response(bytes: Int, handles: Int)
  case serviceError(ServiceWireError)
  case failure(ServiceWireError)
}

/// The channel edge one blocking service client uses. The runtime owns the
/// fixed wire header apart from the transaction, canonical padding and
/// response identity validation; the conformance owns transaction freshness,
/// entry into the channel and ownership of handles that arrive attached to a
/// response the runtime refuses to dispatch.
public protocol ServiceClientChannel: ~Copyable {
  /// Perform one blocking `Channel.call`. The implementation is the
  /// transport specified by LibTessera: before entering the kernel it writes
  /// a fresh nonzero transaction identifier into the first eight bytes of
  /// `request`, and the kernel matches the reply to that transaction. Request
  /// handles are under the channel's ordinary ownership rules once this
  /// operation is entered. The response buffers are caller-pinned for the
  /// operation and are never retained by the transport.
  mutating func call(
    request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceClientTransportOutcome

  /// Close response handles the runtime will not hand to generated decoding.
  /// A malformed response can still have moved capabilities into the client;
  /// neither silently keeping them nor dispatching them as though the message
  /// were understood preserves ownership. The transport knows how to close
  /// names in this process's table.
  mutating func closeUndispatchedResponseHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int)
}

/// The body encoding edge of one generated service method. The encoder
/// writes only bytes after the 24-byte wire header, stages handles in field
/// order and returns exact counts. Nil means the arguments or output shape
/// are invalid; nothing is then offered to the channel and the handles remain
/// the caller's responsibility.
public protocol ServiceClientRequestEncoder {
  mutating func encodeRequestBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)?
}

/// Why one call cannot produce a typed service reply. Transport errors keep
/// their structured kernel error exactly. `neededHandles` is asynchronous
/// BufferTooSmall completion evidence when the transport provides it; it is
/// not part of the structured Error word and is zero for every transport
/// failure without such evidence. Malformed generated requests never enter
/// the channel; malformed transport or response evidence is not decoded as a
/// service result by partial-header guessing.
public enum ServiceClientFailure: Equatable {
  case malformedRequest
  case malformedTransport
  case malformedResponse
  case responseIdentityMismatch
  case transport(ServiceWireError, neededHandles: Int = 0)
}

/// The validated outcome of one service call. A successful reply exposes the
/// response version and only the protocol-defined high flag bits because
/// method versioning belongs to generated code, while the transaction,
/// ordinal and low transport shape have already been proved. The body count
/// is the canonical padded body byte count after the fixed header; generated
/// decoding reads from the caller's response buffer and still performs its
/// own field and trailing-padding validation. The blocking runtime returns it
/// directly; the asynchronous runtime returns the same validated outcome when
/// the call's completion is consumed.
public enum ServiceClientOutcome: Equatable {
  case reply(version: UInt32, flags: UInt32, bodyBytes: Int, handles: Int)
  case serviceError(ServiceWireError)
  case failed(ServiceClientFailure)
}

/// One encoded canonical request, internal to the service-client runtimes.
enum ServiceClientEncodedRequest {
  case encoded(bytes: Int, handles: Int)
  case malformed
}

/// One response validation verdict before transport-specific handle cleanup.
enum ServiceClientResponseValidation: Equatable {
  case reply(version: UInt32, flags: UInt32, bodyBytes: Int, handles: Int)
  case serviceError(ServiceWireError)
  case malformedTransport
  case malformedResponse
  case responseIdentityMismatch
}

/// Encode the fixed header and generated body of one service request. This
/// is the shared transport-identity half of the blocking and asynchronous
/// clients: LibTessera still owns the transaction bytes when the channel is
/// entered, while this runtime owns every other header field and canonical
/// final padding.
@_semantics("tarwin.context.any")
func serviceClientEncodeRequest<Encoder: ServiceClientRequestEncoder>(
  ordinal: UInt64,
  version: UInt32,
  protocolFlags: UInt32,
  encoder: inout Encoder,
  request: UnsafeMutableRawBufferPointer,
  requestHandles: UnsafeMutableBufferPointer<UInt64>
) -> ServiceClientEncodedRequest {
  guard protocolFlags & ServiceWireFormat.definedFlags == 0 else { return .malformed }
  var headerWriter = unsafe ServiceWireWriter(into: request)
  guard headerWriter.writeUInt64(0), headerWriter.writeUInt64(ordinal),
    headerWriter.writeUInt32(protocolFlags), headerWriter.writeUInt32(version),
    headerWriter.position == ServiceWireFormat.headerBytes
  else { return .malformed }

  let requestBodyCapacity = request.count - ServiceWireFormat.headerBytes
  guard let encoded = unsafe encoder.encodeRequestBody(
    into: UnsafeMutableRawBufferPointer(
      start: request.baseAddress?.advanced(by: ServiceWireFormat.headerBytes),
      count: requestBodyCapacity),
    handles: requestHandles)
  else { return .malformed }
  guard encoded.bytes >= 0, encoded.bytes <= requestBodyCapacity,
    encoded.handles >= 0, encoded.handles <= requestHandles.count,
    let padding = ServiceWireFormat.padding(before: encoded.bytes, alignment: 8),
    encoded.bytes + padding <= requestBodyCapacity
  else { return .malformed }
  for index in encoded.bytes..<(encoded.bytes + padding) {
    unsafe request[ServiceWireFormat.headerBytes + index] = 0
  }
  return .encoded(
    bytes: ServiceWireFormat.headerBytes + encoded.bytes + padding,
    handles: encoded.handles)
}

/// Validate one successful transport response against the transaction and
/// method ordinal it answers. The response buffer is caller pinned and
/// `byteCount`/`handleCount` are untrusted transport evidence. This helper
/// performs no handle closing: callers own that transport operation because
/// impossible counts still require the closable prefix to be contained.
@_semantics("tarwin.context.any")
func serviceClientValidateResponse(
  response: UnsafeRawBufferPointer,
  responseHandleCapacity: Int,
  byteCount: Int,
  handleCount: Int,
  transaction: UInt64,
  ordinal: UInt64
) -> ServiceClientResponseValidation {
  guard byteCount >= 0, byteCount <= response.count,
    handleCount >= 0, handleCount <= responseHandleCapacity
  else { return .malformedTransport }
  guard byteCount >= ServiceWireFormat.headerBytes,
    (byteCount - ServiceWireFormat.headerBytes) & 7 == 0
  else { return .malformedResponse }

  let responseBytes = unsafe UnsafeRawBufferPointer(
    start: response.baseAddress, count: byteCount)
  guard let responseHeader = unsafe ServiceWireHeader(parsing: responseBytes),
    responseHeader.isResponse
  else { return .malformedResponse }
  guard responseHeader.transaction == transaction, responseHeader.ordinal == ordinal else {
    return .responseIdentityMismatch
  }

  if responseHeader.kind == .errorResponse {
    guard byteCount == ServiceWireFormat.headerBytes + 16, handleCount == 0,
      let error = unsafe serviceResponseError(responseBytes)
    else { return .malformedResponse }
    return .serviceError(error)
  }

  return .reply(
    version: responseHeader.version,
    flags: responseHeader.flags & ~ServiceWireFormat.definedFlags,
    bodyBytes: byteCount - ServiceWireFormat.headerBytes,
    handles: handleCount)
}

/// Fixed-storage client half of the synchronous service transport (Tarwin
/// §16.4 rule 5, LibTessera §10.3).
///
/// Generated RIDL clients supply method-specific body encoding and decoding.
/// This runtime supplies the parts no generated method may reinterpret: the
/// fixed request header apart from the transaction LibTessera owns, canonical
/// zero final padding, one entry into the blocking channel transport,
/// response transaction and ordinal matching against the transaction the
/// transport actually sent, rejection of request/event contamination, exact
/// error-reply shape and ownership cleanup for handles attached to a response
/// that cannot be dispatched. It allocates nothing and keeps no message
/// history.
public enum ServiceClient {

  /// Close only the handle-prefix evidence that can legally be closed. Counts
  /// outside the transport buffer are malformed before this point; clamping
  /// here is containment of bad transport evidence, not acceptance of it.
  private static func closeResponseHandles<Channel: ServiceClientChannel & ~Copyable>(
    channel: inout Channel,
    handles: UnsafeMutableBufferPointer<UInt64>,
    count: Int
  ) {
    let closable = max(0, min(count, handles.count))
    if closable != 0 {
      unsafe channel.closeUndispatchedResponseHandles(handles, count: closable)
    }
  }

  /// Encode, send and validate one blocking request–reply call.
  ///
  /// `request` and `response` are independent caller-pinned message buffers,
  /// each at least the fixed 24-byte header and no larger than one channel
  /// message. `requestHandles` and `responseHandles` are the matching fixed
  /// transport arrays. `protocolFlags` carries only the protocol-defined
  /// bits above the wire format's three transport bits; setting a low bit is
  /// a malformed generated request because response, error and event routing
  /// are never method data. The generated encoder runs before the channel is
  /// entered; if its counts are impossible, no request handles move and the
  /// result is `.failed(.malformedRequest)`.
  ///
  /// Once the transport is entered, request-handle ownership is exactly the
  /// channel's contract. The transaction-bearing request image is validated
  /// for success, service-error and transport-failure outcomes alike, and an
  /// inexact structured transport failure is malformed transport evidence
  /// rather than a kernel result. A well-formed service error is returned as structured
  /// service evidence whether the transport classified it directly or the
  /// response carried the exact wire error reply. Every other response shape
  /// is validated before generated decoding may consume it; handles attached
  /// to malformed evidence are closed through the transport.
  @_semantics("tarwin.context.any")
  public static func call<
    Channel: ServiceClientChannel & ~Copyable,
    Encoder: ServiceClientRequestEncoder
  >(
    channel: inout Channel,
    ordinal: UInt64,
    version: UInt32,
    protocolFlags: UInt32 = 0,
    encoder: inout Encoder,
    request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeMutableBufferPointer<UInt64>,
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceClientOutcome {
    precondition(request.count >= ServiceWireFormat.headerBytes && request.count <= 65_536)
    precondition(response.count >= ServiceWireFormat.headerBytes && response.count <= 65_536)
    precondition(requestHandles.count <= 64)
    precondition(responseHandles.count <= 64)

    // Transaction zero is not a publishable request; it is only the
    // deterministic scratch value in this pre-transport header. LibTessera's
    // `Channel.call` owns freshness and replaces these eight bytes before
    // entering the kernel, which is why this runtime never mints a second
    // transaction of its own. The low three flag bits are transport shape and
    // likewise stay owned here; generated protocols may use only the high
    // bits the wire format preserves for protocol data.
    let encodedRequest = unsafe serviceClientEncodeRequest(
      ordinal: ordinal, version: version, protocolFlags: protocolFlags,
      encoder: &encoder, request: request, requestHandles: requestHandles)
    guard case .encoded(let requestBytes, let requestHandleCount) = encodedRequest else {
      return .failed(.malformedRequest)
    }

    let outcome = unsafe channel.call(
      request: UnsafeMutableRawBufferPointer(start: request.baseAddress, count: requestBytes),
      requestHandles: UnsafeBufferPointer(
        start: requestHandles.baseAddress, count: requestHandleCount),
      response: response,
      responseHandles: responseHandles)

    // The transaction edge belongs to every entered call, including one the
    // transport reports as a synchronous failure or a kernel-classified error.
    // Otherwise a malformed transport could return authoritative error evidence
    // for a request it never proved was the request the kernel matched.
    let sentBytes = unsafe UnsafeRawBufferPointer(start: request.baseAddress, count: requestBytes)
    guard let sent = unsafe ServiceWireHeader(parsing: sentBytes), sent.isRequest,
      sent.ordinal == ordinal, sent.flags == protocolFlags, sent.version == version
    else {
      if case .response(_, let handleCount) = outcome {
        unsafe closeResponseHandles(channel: &channel, handles: responseHandles, count: handleCount)
      }
      return .failed(.malformedTransport)
    }

    switch outcome {
    case .failure(let error):
      return error.isWireExact
        ? .failed(.transport(error)) : .failed(.malformedTransport)
    case .serviceError(let error):
      return error.isWireExact ? .serviceError(error) : .failed(.malformedTransport)
    case .response(let byteCount, let handleCount):
      let validation = unsafe serviceClientValidateResponse(
        response: UnsafeRawBufferPointer(start: response.baseAddress, count: response.count),
        responseHandleCapacity: responseHandles.count,
        byteCount: byteCount, handleCount: handleCount,
        transaction: sent.transaction, ordinal: ordinal)
      switch validation {
      case .reply(let version, let flags, let bodyBytes, let handles):
        return .reply(version: version, flags: flags, bodyBytes: bodyBytes, handles: handles)
      case .serviceError(let error):
        return .serviceError(error)
      case .malformedTransport:
        unsafe closeResponseHandles(channel: &channel, handles: responseHandles, count: handleCount)
        return .failed(.malformedTransport)
      case .malformedResponse:
        unsafe closeResponseHandles(channel: &channel, handles: responseHandles, count: handleCount)
        return .failed(.malformedResponse)
      case .responseIdentityMismatch:
        unsafe closeResponseHandles(channel: &channel, handles: responseHandles, count: handleCount)
        return .failed(.responseIdentityMismatch)
      }
    }
  }
}
