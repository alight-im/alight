import LibTesseraNative
import LibTesseraTarwin
import TarwinIPC
import TarwinIPCServices

// User-space service transports (Tarwin.md section 16.4). The production
// ordering and wire validation live in `TarwinIPCServices.ServiceLoop` and
// `ServiceEventWriter`; these values are the transport edge those generic
// implementations ask for. Keeping the adapters in a target of their own
// preserves the allocation-free LibTesseraNative core: only a service that
// runs the production loop or event writer links this composition.

/// A synchronous service endpoint transported by LibTessera.
///
/// The value adapts `Service.receive` and the waiting form of
/// `Service.reply` to `TarwinIPCServices.ServiceLoopChannel`: one
/// caller-pinned message buffer is both the reply storage and the
/// next-request storage, and one caller-pinned handle buffer is both the
/// reply-handle list and the next request's handle storage. The conversion
/// between raw service-loop handle words and typed LibTessera handles is
/// fixed scratch inside the transport; neither receiving nor replying
/// allocates.
///
/// The endpoint handle remains owned by the caller in the ordinary object
/// sense. Destroying the transport does not close it.
public struct LibTesseraServiceChannel<G: NativeGate>: ServiceLoopChannel, ~Copyable {
  public var tessera: LibTessera<G>
  public let endpoint: Handle
  private var handleScratch: InlineArray<64, Handle>

  public init(tessera: LibTessera<G>, endpoint: Handle) {
    self.tessera = tessera
    self.endpoint = endpoint
    handleScratch = InlineArray<64, Handle>(repeating: .invalid)
  }

  /// Receive the next request into the caller's fixed storage. Nil is the
  /// transport ending without a request: peer death, cancellation or a
  /// channel error. The handle words written are the first `handles` entries
  /// of `output`, in the order the channel message carried them.
  public mutating func receive(
    into message: UnsafeMutableRawBufferPointer,
    handles output: UnsafeMutableBufferPointer<UInt64>
  ) -> (transaction: UInt64, bytes: Int, handles: Int)? {
    guard output.count <= MessageEncoder.maximumHandles else { return nil }
    return withUnsafeMutableBytes(of: &handleScratch) { raw in
      let bound = raw.bindMemory(to: Handle.self)
      let scratch = UnsafeMutableBufferPointer<Handle>(
        start: bound.baseAddress, count: output.count)
      do {
        let request = try tessera.serviceReceive(
          endpoint, request: message, handles: scratch)
        guard request.handles <= output.count else { return nil }
        for index in 0..<request.handles { output[index] = scratch[index].raw }
        return (request.transaction, request.bytes, request.handles)
      } catch {
        return nil
      }
    }
  }

  /// Answer `transaction` and wait for the next request in the same kernel
  /// entry. The result uses the transport-neutral three-edge shape of a
  /// service loop: a fused next request, a reply that was accepted without
  /// one, or failure before the reply was accepted.
  public mutating func replyAndReceive(
    transaction: UInt64,
    message: UnsafeMutableRawBufferPointer,
    responseBytes: Int,
    responseHandles: Int,
    handles output: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopNext {
    guard output.count <= MessageEncoder.maximumHandles,
      responseHandles >= 0, responseHandles <= output.count
    else { return .failed }
    return withUnsafeMutableBytes(of: &handleScratch) { raw in
      let bound = raw.bindMemory(to: Handle.self)
      let scratch = UnsafeMutableBufferPointer<Handle>(
        start: bound.baseAddress, count: output.count)
      for index in 0..<responseHandles {
        scratch[index] = Handle(raw: output[index])
      }
      do {
        let next = try tessera.serviceReplyAndReceive(
          endpoint, transaction: transaction, message: message,
          responseBytes: responseBytes, handles: scratch,
          responseHandles: responseHandles)
        switch next {
        case .request(let request):
          guard request.handles <= output.count else { return .failed }
          for index in 0..<request.handles { output[index] = scratch[index].raw }
          return .request(
            transaction: request.transaction, bytes: request.bytes,
            handles: request.handles)
        case .ended:
          // Every `.ended` outcome means the reply was accepted. Why the
          // fused wait produced no request is intentionally invisible here:
          // the loop's correct continuation is the same plain receive.
          return .replied
        }
      } catch {
        return .failed
      }
    }
  }

  /// Close handles of a message the service never dispatched. These handles
  /// were moved to the server by the channel even when the message carrying
  /// them was malformed. Closing is deliberately independent per handle: one
  /// bad name must not strand the later capabilities the kernel did deliver.
  public mutating func closeUndispatchedHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    guard count >= 0 else { return }
    let upper = min(count, handles.count)
    for index in 0..<upper {
      do {
        try tessera.handleClose(Handle(raw: handles[index]))
      } catch {
        // The transport has no recovery channel for a close failure. Continue:
        // every other handle is still an independently leaked capability.
      }
    }
    for index in 0..<upper { handles[index] = 0 }
  }
}

/// A blocking service-client endpoint transported by LibTessera.
///
/// This is the user-process `ServiceClientChannel` edge specified by
/// section 16.4: `ServiceClient` owns the wire header apart from the
/// transaction, while this adapter lets `Channel.call` mint that transaction,
/// enters the kernel once and converts its typed handle table without heap
/// allocation. Request-handle ownership is exactly the channel contract from
/// the moment the call is entered. In particular, a refusal after the kernel
/// has accepted the message may already have moved those handles; the adapter
/// neither duplicates them nor attempts a rollback the channel does not have.
///
/// `deadline` is the absolute kernel deadline of every call made through the
/// transport. Keeping it transport configuration rather than generated-method
/// input preserves the runtime's fixed call shape; a client with a different
/// policy constructs a second transport value over the same endpoint. The
/// endpoint handle remains owned by the caller and is not closed here.
public struct LibTesseraClientChannel<G: NativeGate>: ServiceClientChannel, ~Copyable {
  public var tessera: LibTessera<G>
  public let endpoint: Handle
  public let deadline: UInt64
  private var transactions: TransactionIds
  private var requestHandleScratch: InlineArray<64, Handle>
  private var responseHandleScratch: InlineArray<64, Handle>

  public init(tessera: LibTessera<G>, endpoint: Handle, deadline: UInt64 = Deadline.never) {
    self.tessera = tessera
    self.endpoint = endpoint
    self.deadline = deadline
    transactions = TransactionIds()
    requestHandleScratch = InlineArray<64, Handle>(repeating: .invalid)
    responseHandleScratch = InlineArray<64, Handle>(repeating: .invalid)
  }

  @inline(__always)
  private func serviceError(_ error: TesseraError) -> ServiceWireError {
    ServiceWireError(
      code: error.code.rawValue, subsystem: error.subsystem.rawValue,
      flags: error.flags, detail: error.detail)
  }

  /// Perform one blocking request and copy whatever reply the kernel placed
  /// in the caller's storage. The transport reports counts exactly as channel
  /// evidence; `ServiceClient` is the production validator that decides
  /// whether those bytes are a reply, a structured service error or malformed
  /// transport evidence. Local pre-entry shape failures and kernel failures
  /// are both `.failure` because neither produced a response.
  public mutating func call(
    request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceClientTransportOutcome {
    guard requestHandles.count <= MessageEncoder.maximumHandles,
      responseHandles.count <= MessageEncoder.maximumHandles
    else {
      return .failure(
        ServiceWireError(code: ErrorCode.outOfRange.rawValue, subsystem: 0, flags: 0, detail: 0))
    }
    return withUnsafeMutableBytes(of: &requestHandleScratch) { requestRaw in
      withUnsafeMutableBytes(of: &responseHandleScratch) { responseRaw in
        let requestBound = requestRaw.bindMemory(to: Handle.self)
        let requestScratch = UnsafeMutableBufferPointer<Handle>(
          start: requestBound.baseAddress, count: MessageEncoder.maximumHandles)
        let responseBound = responseRaw.bindMemory(to: Handle.self)
        let responseScratch = UnsafeMutableBufferPointer<Handle>(
          start: responseBound.baseAddress, count: MessageEncoder.maximumHandles)
        for index in 0..<requestHandles.count {
          requestScratch[index] = Handle(raw: requestHandles[index])
        }
        do {
          let counts = try tessera.channelCall(
            endpoint, request: request,
            requestHandles: UnsafeBufferPointer(
              start: requestScratch.baseAddress, count: requestHandles.count),
            response: response,
            responseHandles: UnsafeMutableBufferPointer(
              start: responseScratch.baseAddress, count: responseHandles.count),
            deadline: deadline, transactions: transactions)
          guard counts.handles >= 0, counts.handles <= responseHandles.count else {
            return .failure(
              ServiceWireError(
                code: ErrorCode.internal.rawValue, subsystem: Subsystem.kernel.rawValue,
                flags: TesseraError.hasBackendCode, detail: 0))
          }
          for index in 0..<counts.handles { responseHandles[index] = responseScratch[index].raw }
          return .response(bytes: counts.bytes, handles: counts.handles)
        } catch let error as TesseraError {
          return .failure(serviceError(error))
        } catch {
          return .failure(
            ServiceWireError(
              code: ErrorCode.internal.rawValue, subsystem: Subsystem.kernel.rawValue,
              flags: TesseraError.hasBackendCode, detail: 0))
        }
      }
    }
  }

  /// Close response handles of a message the client runtime refused to
  /// dispatch. The kernel moved each capability into this process when the
  /// response arrived even if the surrounding message is malformed; closing
  /// is independent per name so one stale name cannot strand the others.
  public mutating func closeUndispatchedResponseHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    guard count >= 0 else { return }
    let upper = min(count, handles.count)
    for index in 0..<upper {
      do {
        try tessera.handleClose(Handle(raw: handles[index]))
      } catch {
        // There is no recovery channel for a close failure. Continue closing
        // the independently owned names that follow it.
      }
    }
    for index in 0..<upper { handles[index] = 0 }
  }
}

/// The one-way publication edge of a service event channel.
///
/// It is the direct `TarwinIPCServices.ServiceEventChannel` implementation
/// for a user process: one typed-handle conversion into fixed scratch and
/// then one `Channel.write`, with no allocation, queue or second event
/// protocol.
public struct LibTesseraEventChannel<G: NativeGate>: ServiceEventChannel, ~Copyable {
  public var tessera: LibTessera<G>
  public let endpoint: Handle
  private var handleScratch: InlineArray<64, Handle>

  public init(tessera: LibTessera<G>, endpoint: Handle) {
    self.tessera = tessera
    self.endpoint = endpoint
    handleScratch = InlineArray<64, Handle>(repeating: .invalid)
  }

  /// Write one already-framed event. The result is only whether the channel
  /// accepted the write. Once the syscall is entered, handle ownership is
  /// exactly `channelWrite`'s contract; this adapter neither duplicates nor
  /// closes handles around that edge.
  public mutating func writeEvent(
    _ message: UnsafeRawBufferPointer,
    handles input: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    guard input.count <= MessageEncoder.maximumHandles else { return false }
    return withUnsafeMutableBytes(of: &handleScratch) { raw in
      let bound = raw.bindMemory(to: Handle.self)
      let scratch = UnsafeMutableBufferPointer<Handle>(
        start: bound.baseAddress, count: input.count)
      for index in 0..<input.count { scratch[index] = Handle(raw: input[index]) }
      do {
        try tessera.channelWrite(
          endpoint, bytes: message,
          handles: UnsafeBufferPointer(start: scratch.baseAddress, count: scratch.count))
        return true
      } catch {
        return false
      }
    }
  }
}

/// The receiving edge of a dedicated service-event channel.
///
/// The endpoint must be the service's one-way event publication endpoint:
/// every message on it is an event candidate. This adapter intentionally does
/// not invent a second demultiplexing protocol. Where a process multiplexes
/// events with replies or ordinary input on one channel, the channel pump
/// that owns that multiplexing is the correct `ServiceEventReadChannel`; this
/// value is the pump-free transport for the dedicated shape services use.
///
/// Reading is nonblocking because `Channel.read` is nonblocking: `ShouldWait`
/// is `.empty`, every other channel failure is `.failed`, and a successful
/// read has already moved its handles into this process. Those handles are
/// converted through fixed scratch and then owned exactly as the runtime's
/// dispatch or cleanup decides.
public struct LibTesseraEventReadChannel<G: NativeGate>: ServiceEventReadChannel, ~Copyable {
  public var tessera: LibTessera<G>
  public let endpoint: Handle
  private var handleScratch: InlineArray<64, Handle>

  public init(tessera: LibTessera<G>, endpoint: Handle) {
    self.tessera = tessera
    self.endpoint = endpoint
    handleScratch = InlineArray<64, Handle>(repeating: .invalid)
  }

  /// Read at most one event candidate into caller-pinned storage. Counts are
  /// transport evidence, not truth: the production event reader validates
  /// them before exposing the message or handles to generated decoding.
  public mutating func readEvent(
    into message: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceEventTransportRead {
    guard handles.count <= MessageEncoder.maximumHandles else { return .failed }
    return withUnsafeMutableBytes(of: &handleScratch) { raw in
      let bound = raw.bindMemory(to: Handle.self)
      let scratch = UnsafeMutableBufferPointer<Handle>(
        start: bound.baseAddress, count: handles.count)
      do {
        let counts = try tessera.channelRead(endpoint, bytes: message, handles: scratch)
        guard counts.handles >= 0, counts.handles <= handles.count else { return .failed }
        for index in 0..<counts.handles { handles[index] = scratch[index].raw }
        return .message(bytes: counts.bytes, handles: counts.handles)
      } catch let error as TesseraError {
        return error.code == .shouldWait ? .empty : .failed
      } catch {
        return .failed
      }
    }
  }

  /// Close handles attached to an event the runtime cannot dispatch. Every
  /// close is independent and the consumed words are zeroed even when one
  /// name was already closed, so malformed-event cleanup cannot accidentally
  /// become a second owner of the remaining capabilities.
  public mutating func closeUndispatchedEventHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    guard count >= 0 else { return }
    let upper = min(count, handles.count)
    for index in 0..<upper {
      do {
        try tessera.handleClose(Handle(raw: handles[index]))
      } catch {
        // Continue: the other delivered capabilities are independently owned.
      }
    }
    for index in 0..<upper { handles[index] = 0 }
  }
}
