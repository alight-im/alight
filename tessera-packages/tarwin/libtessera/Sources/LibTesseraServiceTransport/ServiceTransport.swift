import LibTesseraNative
import LibTesseraTarwin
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
