import TarwinIPC

/// What the asynchronous channel transport reports for one submitted call.
/// `.submitted` means the request entered `Channel.call` and exactly one
/// Service completion is now owed; `.failure` is the synchronous refusal of
/// that submission, after which no completion will arrive. The structured
/// value is transport evidence and is validated before use.
public enum ServiceAsyncClientSubmitOutcome: Equatable {
  case submitted
  case failure(ServiceWireError)
}

/// What the asynchronous channel transport reports for one cancellation
/// request. `.operations` is `Port.cancel`'s exact count of in-flight
/// operations accepted for cancellation; zero means the operation was already
/// terminal or none was pending under that key. `.failure` is the synchronous
/// refusal of the cancellation call itself. Cancellation never replaces the
/// submitted operation's owed terminal completion.
public enum ServiceAsyncClientCancelOutcome: Equatable {
  case operations(UInt64)
  case failure(ServiceWireError)
}

/// The channel edge one asynchronous service client uses. A user-process
/// implementation is the direct adapter over LibTessera's asynchronous
/// `Channel.call`: it owns the completion port and transaction source,
/// writes the fresh transaction into the first eight bytes of
/// `request`, enters the kernel once with the operation's deadline and key
/// and pins the response storage until the
/// completion is consumed. This runtime deliberately does not duplicate that
/// transaction ownership. Request handles are under the channel's ordinary
/// ownership rules once submission is entered.
public protocol ServiceAsyncClientChannel: ~Copyable {
  /// Submit one asynchronous `Channel.call`. The request and response buffers
  /// are caller-pinned message storage. The implementation may mutate only
  /// the first eight request bytes to install the fresh nonzero transaction;
  /// every other header field, the body and the final padding are already
  /// canonical wire data and must reach the kernel unchanged.
  mutating func submitCall(
    request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>,
    deadline: UInt64,
    key: UInt64
  ) -> ServiceAsyncClientSubmitOutcome

  /// Cancel every in-flight operation on the completion port under `key`, as
  /// `Port.cancel` specifies. A client table gives each operation a distinct
  /// key, so a correct transport accepts at most one operation here. This is
  /// only a cancellation request: the terminal Service completion is still
  /// owed and must be consumed before the operation's pinned storage is reused.
  mutating func cancelCall(key: UInt64) -> ServiceAsyncClientCancelOutcome

  /// Close response handles the runtime will not hand to generated decoding.
  /// A malformed successful completion can still have moved capabilities into
  /// the client; neither silently keeping them nor dispatching them as though
  /// the message were understood preserves ownership.
  mutating func closeUndispatchedResponseHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int)
}

/// The result of submitting one asynchronous service call. The transaction is
/// the nonzero identifier the transport actually wrote into the request; the
/// generated client keeps it with its pinned response storage and passes it
/// back to `complete` when the matching Service completion arrives.
public enum ServiceAsyncClientSubmission: Equatable {
  case submitted(transaction: UInt64)
  case failed(ServiceClientFailure)
}

/// The validated result of requesting cancellation of one asynchronous
/// service call. A nonzero count means the port accepted in-flight work for
/// cancellation; zero means it was already terminal or absent. In both cases
/// the client operation ends only when its one terminal completion is consumed.
public enum ServiceAsyncClientCancellation: Equatable {
  case operations(UInt64)
  case failed(ServiceClientFailure)
}

/// Fixed-storage client half of the asynchronous service transport (Tarwin
/// §16.5, LibTessera §10.3).
///
/// Generated RIDL clients use this runtime when a method call must complete
/// on a port rather than block the calling thread. Submission owns the same
/// canonical request shape as `ServiceClient`; completion validates the same
/// response identity and ownership rules. The runtime keeps no transaction
/// table, allocation or message history: generated or application code already
/// owns operation keys and pinned response storage, and this implementation
/// validates exactly one completion against exactly one transaction.
public enum ServiceAsyncClient {
  /// Completion kind assigned to asynchronous `Channel.call` (Service).
  /// Completion demultiplexing normally uses the caller-selected key first;
  /// validating the kind as well prevents a malformed transport edge from
  /// feeding another operation's packet to generated service decoding.
  public static var completionKind: UInt32 { 10 }

  /// The completion flag meaning more packets follow for one operation. A
  /// service call is terminal exactly once, so this bit is contradictory in
  /// its completion; other flag bits remain open to the port contract.
  public static var multishotFlag: UInt32 { 1 }

  private static var kernelSubsystem: UInt16 { 1 }

  private static func closeResponseHandles<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    handles: UnsafeMutableBufferPointer<UInt64>,
    count: Int
  ) {
    let closable = max(0, min(count, handles.count))
    if closable != 0 {
      unsafe channel.closeUndispatchedResponseHandles(handles, count: closable)
    }
  }

  /// Request cancellation of the in-flight operations submitted under `key`.
  /// This is the client-runtime spelling of LibTessera's `Port.cancel` rule
  /// for asynchronous calls. The exact terminal completion still owns the end
  /// of the operation, so response storage remains pinned after this returns.
  /// A malformed transport error is malformed transport evidence rather than
  /// a service or kernel cancellation result.
  @_semantics("tarwin.context.any")
  public static func cancel<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    key: UInt64
  ) -> ServiceAsyncClientCancellation {
    switch channel.cancelCall(key: key) {
    case .operations(let count): return .operations(count)
    case .failure(let error):
      return error.isWireExact
        ? .failed(.transport(error)) : .failed(.malformedTransport)
    }
  }

  /// Encode and submit one asynchronous service request.
  ///
  /// The buffer preconditions are those of one channel message. `protocolFlags`
  /// may contain only the protocol-defined bits above RESPONSE, ERROR and
  /// EVENT. A malformed generated request never enters the channel and moves
  /// no handles. Once submission is entered, request-handle ownership is the
  /// channel contract even when the transport refuses the call synchronously.
  ///
  /// After `.submitted` the transport must have written a fresh nonzero
  /// transaction into the first eight bytes while preserving every other
  /// request byte. The returned transaction is therefore read back from the
  /// exact request image the kernel matched, not trusted as a second piece of
  /// transport metadata.
  @_semantics("tarwin.context.any")
  public static func submit<
    Channel: ServiceAsyncClientChannel & ~Copyable,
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
    responseHandles: UnsafeMutableBufferPointer<UInt64>,
    deadline: UInt64,
    key: UInt64
  ) -> ServiceAsyncClientSubmission {
    precondition(request.count >= ServiceWireFormat.headerBytes && request.count <= 65_536)
    precondition(response.count >= ServiceWireFormat.headerBytes && response.count <= 65_536)
    precondition(requestHandles.count <= 64)
    precondition(responseHandles.count <= 64)

    let encodedRequest = unsafe serviceClientEncodeRequest(
      ordinal: ordinal, version: version, protocolFlags: protocolFlags,
      encoder: &encoder, request: request, requestHandles: requestHandles)
    guard case .encoded(let requestBytes, let requestHandleCount) = encodedRequest else {
      return .failed(.malformedRequest)
    }

    let outcome = unsafe channel.submitCall(
      request: UnsafeMutableRawBufferPointer(start: request.baseAddress, count: requestBytes),
      requestHandles: UnsafeBufferPointer(
        start: requestHandles.baseAddress, count: requestHandleCount),
      response: response,
      responseHandles: responseHandles,
      deadline: deadline, key: key)
    switch outcome {
    case .failure(let error):
      return error.isWireExact
        ? .failed(.transport(error)) : .failed(.malformedTransport)
    case .submitted:
      let sentBytes = unsafe UnsafeRawBufferPointer(start: request.baseAddress, count: requestBytes)
      guard let sent = unsafe ServiceWireHeader(parsing: sentBytes), sent.isRequest,
        sent.ordinal == ordinal, sent.flags == protocolFlags, sent.version == version
      else { return .failed(.malformedTransport) }
      return .submitted(transaction: sent.transaction)
    }
  }

  /// Validate the terminal Service completion of one submitted call.
  ///
  /// `transaction` and `ordinal` are the values returned by or supplied to
  /// `submit`; generated code has already used the key passed to submission to route
  /// the packet. A kernel-subsystem error is a transport terminal outcome
  /// (timeout, cancellation, peer close, capacity failure and the like);
  /// result1 capacity evidence is exact completion evidence and is never
  /// treated as a moved object even though this one-transaction outcome type
  /// does not preserve it separately. An
  /// exact error in another subsystem is service evidence copied from the
  /// reply. On success the response bytes are validated before generated
  /// result decoding may consume them, and handles attached to malformed
  /// evidence are closed through the transport.
  ///
  /// The function performs fixed work only: one packet validation, one fixed
  /// header parse and bounded count arithmetic. It never scans completion or
  /// transaction history.
  @_semantics("tarwin.context.any")
  public static func complete<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    completion: PortPacket,
    transaction: UInt64,
    ordinal: UInt64,
    response: UnsafeRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceClientOutcome {
    precondition(response.count >= ServiceWireFormat.headerBytes && response.count <= 65_536)
    precondition(responseHandles.count <= 64)
    guard transaction != 0, completion.kind == completionKind, completion.flags == 0
    else { return .failed(.malformedTransport) }

    if completion.error != 0 {
      // §5.2's cross-field exactness rule is result0 == 0 for every error.
      // result1 is not a result object there: kernel transport evidence such
      // as BufferTooSmall uses it for the needed handle capacity. A copied
      // service error has no such transport evidence and keeps both lanes zero.
      guard completion.result0 == 0,
        completion.subsystem == kernelSubsystem || completion.result1 == 0
      else { return .failed(.malformedTransport) }
      let error = ServiceWireError(
        code: completion.error, subsystem: completion.subsystem,
        flags: completion.errorFlags, detail: completion.detail)
      guard error.isWireExact else { return .failed(.malformedTransport) }
      return error.subsystem == kernelSubsystem
        ? .failed(.transport(error)) : .serviceError(error)
    }

    // Completion exactness gives a success no error metadata and no detail;
    // accepting either would let a malformed transport edge smuggle a second
    // meaning into an otherwise successful response. Once kind and terminal
    // flags identify this as the call's completion, result1 is also evidence
    // of how many capabilities the kernel attempted to install even when the
    // rest of the packet is contradictory, so malformed success metadata is
    // contained by the same all-or-nothing cleanup as malformed counts.
    let completionHandleEvidence = completion.result1 >= UInt64(responseHandles.count)
      ? responseHandles.count : Int(completion.result1)
    guard completion.subsystem == 0, completion.errorFlags == 0, completion.detail == 0,
      completion.result0 <= UInt64(Int.max), completion.result1 <= UInt64(Int.max)
    else {
      unsafe closeResponseHandles(
        channel: &channel, handles: responseHandles, count: completionHandleEvidence)
      return .failed(.malformedTransport)
    }
    let byteCount = Int(completion.result0)
    let handleCount = Int(completion.result1)
    let validation = unsafe serviceClientValidateResponse(
      response: response, responseHandleCapacity: responseHandles.count,
      byteCount: byteCount, handleCount: handleCount,
      transaction: transaction, ordinal: ordinal)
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
