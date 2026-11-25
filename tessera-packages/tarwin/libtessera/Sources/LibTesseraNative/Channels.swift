import LibTesseraTarwin
import Synchronization
import TarwinABI

// LibTessera.md section 10.

/// Transaction identifiers for `Channel.call`: process-wide, never zero,
/// never reused while the process lives. Zero is what events carry.
public struct TransactionIds: ~Copyable {
  private let next = Atomic<UInt64>(1)
  public init() {}
  @inline(__always)
  public func take() -> UInt64 {
    next.wrappingAdd(1, ordering: .relaxed).oldValue
  }
}

extension LibTessera {
  public mutating func channelCreate() throws(TesseraError) -> (Handle, Handle) {
    let r = try call(TarwinCall.channelCreate)
    return (Handle(raw: r.first), Handle(raw: r.second))
  }

  /// Sends one message. The handles are moved: on success they belong to
  /// the receiver. A write the kernel refuses for the channel handle itself
  /// (`invalidHandle`, `wrongType`, `accessDenied`) or for the handle list
  /// (a name that is invalid, repeated or lacks Transfer) leaves every
  /// handle with the caller; any other failure (`shouldWait`, `peerClosed`,
  /// a bad payload) has closed them.
  public mutating func channelWrite(
    _ channel: Handle, bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0)
  ) throws(TesseraError) {
    guard bytes.count <= MessageEncoder.maximumBytes, handles.count <= MessageEncoder.maximumHandles
    else { throw TesseraError(.outOfRange) }
    _ = try call(
      TarwinCall.channelWrite, channel.raw, address(bytes.baseAddress), UInt64(bytes.count),
      address(handles.baseAddress), UInt64(handles.count))
  }

  /// Receives one message; returns its byte and handle counts. When either
  /// buffer is too small the message stays queued and the error is
  /// `bufferTooSmall` with the bytes needed in its detail.
  public mutating func channelRead(
    _ channel: Handle, bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(start: nil, count: 0)
  ) throws(TesseraError) -> (bytes: Int, handles: Int) {
    let r = try call(
      TarwinCall.channelRead, channel.raw, address(bytes.baseAddress), UInt64(bytes.count),
      address(handles.baseAddress), UInt64(handles.count))
    return (Int(r.first), Int(r.second))
  }

  /// The size of the next message without dequeuing it.
  public mutating func channelPeek(_ channel: Handle) throws(TesseraError)
    -> (bytes: Int, handles: Int)
  {
    let r = try call(TarwinCall.channelPeek, channel.raw)
    return (Int(r.first), Int(r.second))
  }

  /// Sends `request` and completes on `port` when the matching response
  /// arrives (result0 = response bytes, result1 = response handles), the
  /// deadline passes (`Timeout`) or the peer closes (`PeerClosed`). A fresh
  /// transaction identifier is written into the first eight bytes of
  /// `request` and returned. The response buffers must stay valid until the
  /// completion is dequeued.
  public mutating func channelCall(
    _ channel: Handle, request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0),
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(
      start: nil, count: 0),
    deadline: UInt64, port: Handle, key: UInt64, transactions: borrowing TransactionIds
  ) throws(TesseraError) -> UInt64 {
    guard request.count >= MessageHeader.byteCount else { throw TesseraError(.invalidArgument) }
    guard request.count <= MessageEncoder.maximumBytes,
      requestHandles.count <= MessageEncoder.maximumHandles
    else { throw TesseraError(.outOfRange) }
    let id = transactions.take()
    Wire.put(id, request, 0)
    _ = try callWide(
      TarwinCall.channelCall, count: 12,
      (
        channel.raw, address(request.baseAddress), UInt64(request.count),
        address(requestHandles.baseAddress), UInt64(requestHandles.count),
        address(response.baseAddress), UInt64(response.count),
        address(responseHandles.baseAddress), UInt64(responseHandles.count), deadline, port.raw,
        key
      ))
    return id
  }

  // MARK: Synchronous calls (Tarwin.md section 16.4)

  /// Sends `request` and waits in the kernel for the matching response
  /// (the blocking form of `Channel.call`: no completion port). When a
  /// server thread is parked in `serviceReceive` the kernel switches straight
  /// to it on this thread's scheduling context, and back on its reply.
  /// Returns the response's byte and handle counts; the response and its
  /// handles are in the buffers given. `bufferTooSmall` carries the bytes
  /// the response needs in its detail and leaves it queued on the channel.
  /// A fresh transaction identifier is written into the first eight bytes
  /// of `request`.
  public mutating func channelCall(
    _ channel: Handle, request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0),
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(
      start: nil, count: 0),
    deadline: UInt64, transactions: borrowing TransactionIds
  ) throws(TesseraError) -> (bytes: Int, handles: Int) {
    guard request.count >= MessageHeader.byteCount else { throw TesseraError(.invalidArgument) }
    guard request.count <= MessageEncoder.maximumBytes,
      requestHandles.count <= MessageEncoder.maximumHandles
    else { throw TesseraError(.outOfRange) }
    Wire.put(transactions.take(), request, 0)
    let r = try callWide(
      TarwinCall.channelCall, count: 12,
      (
        channel.raw, address(request.baseAddress), UInt64(request.count),
        address(requestHandles.baseAddress), UInt64(requestHandles.count),
        address(response.baseAddress), UInt64(response.count),
        address(responseHandles.baseAddress), UInt64(responseHandles.count), deadline, 0, 0
      ))
    return (Int(r.first), Int(r.second))
  }

  /// The request-reply transport of generated RIDL clients: one blocking
  /// `Channel.call`, then the reply checked against the request (it is a
  /// response to the same method and transaction) and opened for decoding.
  /// An error reply is thrown as the error it carries.
  public mutating func channelRequest(
    _ channel: Handle, request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0),
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(
      start: nil, count: 0),
    deadline: UInt64, transactions: borrowing TransactionIds
  ) throws(TesseraError) -> MessageDecoder {
    let counts = try channelCall(
      channel, request: request, requestHandles: requestHandles, response: response,
      responseHandles: responseHandles, deadline: deadline, transactions: transactions)
    guard let sent = MessageHeader(wire: UnsafeRawBufferPointer(request)) else {
      throw TesseraError(.invalidArgument)
    }
    var reply = try MessageDecoder(
      bytes: UnsafeRawBufferPointer(rebasing: response[..<counts.bytes]),
      handles: UnsafeBufferPointer(rebasing: responseHandles[..<counts.handles]))
    guard reply.header.flags.contains(.response), !reply.header.flags.contains(.event),
      reply.header.ordinal == sent.ordinal, reply.header.transactionId == sent.transactionId
    else { throw TesseraError(.invalidArgument) }
    try reply.throwIfErrorReply()
    return reply
  }

  /// Waits on the server end of a channel for the next call (train-private
  /// `Service.receive`). When a caller is already in `Channel.call` the
  /// kernel switches straight to this thread on the caller's scheduling
  /// context. The transaction returned names the call in `serviceReply`.
  public mutating func serviceReceive(
    _ channel: Handle, request: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(start: nil, count: 0),
    deadline: UInt64 = Deadline.never
  ) throws(TesseraError) -> ServiceRequest {
    // A request always has a header; offering less can never receive one.
    guard request.count >= MessageHeader.byteCount else { throw TesseraError(.invalidArgument) }
    let r = try call(
      TarwinCall.serviceReceive, channel.raw, address(request.baseAddress),
      UInt64(min(request.count, MessageEncoder.maximumBytes)), address(handles.baseAddress),
      UInt64(min(handles.count, MessageEncoder.maximumHandles)), deadline)
    return ServiceRequest(
      transaction: r.first, bytes: Int(r.second >> 32), handles: Int(r.second & 0xFFFF_FFFF))
  }

  /// Answers the call `transaction` (train-private `Service.reply`) and
  /// switches straight back to the caller when it is still waiting. The
  /// response is a wire message whose header carries the transaction and
  /// the RESPONSE flag. A reply to a call that was cancelled or timed out
  /// succeeds and is discarded. The handles are moved.
  public mutating func serviceReply(
    _ channel: Handle, transaction: UInt64, response: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0)
  ) throws(TesseraError) {
    guard transaction != 0, let header = MessageHeader(wire: response),
      header.transactionId == transaction, header.flags.contains(.response),
      !header.flags.contains(.event)
    else { throw TesseraError(.invalidArgument) }
    guard response.count <= MessageEncoder.maximumBytes,
      handles.count <= MessageEncoder.maximumHandles
    else { throw TesseraError(.outOfRange) }
    _ = try call(
      TarwinCall.serviceReply, channel.raw, transaction, address(response.baseAddress),
      UInt64(response.count), address(handles.baseAddress), UInt64(handles.count))
  }

  /// Answers the call `transaction` and waits for the next one in the same
  /// kernel entry (the waiting form of `Service.reply`): the reply switches
  /// straight back to its caller and leaves this thread waiting as a
  /// receiver, so the next call switches to it without it having run in
  /// between. A server loop is one `serviceReceive` and then this.
  ///
  /// `message` and `handles` are the server's message buffers: the reply is
  /// their first `responseBytes` bytes and `responseHandles` handles, which
  /// are moved, and the next request is written over them. The wait has no
  /// deadline.
  ///
  /// Throws only when nothing was replied. Once the reply is accepted the
  /// result is the next request, or `.ended` with why the wait ended
  /// without one (`peerClosed`; `bufferTooSmall` with the bytes the request
  /// needs, which stays queued for a `serviceReceive` with more room): the
  /// reply went out and must not be sent again.
  public mutating func serviceReplyAndReceive(
    _ channel: Handle, transaction: UInt64, message: UnsafeMutableRawBufferPointer,
    responseBytes: Int,
    handles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(start: nil, count: 0),
    responseHandles: Int = 0
  ) throws(TesseraError) -> ServiceNext {
    guard transaction != 0, responseBytes >= MessageHeader.byteCount,
      responseBytes <= message.count, responseHandles >= 0, responseHandles <= handles.count,
      let header = MessageHeader(
        wire: UnsafeRawBufferPointer(rebasing: message[..<responseBytes])),
      header.transactionId == transaction, header.flags.contains(.response),
      !header.flags.contains(.event)
    else { throw TesseraError(.invalidArgument) }
    guard responseBytes <= MessageEncoder.maximumBytes,
      responseHandles <= MessageEncoder.maximumHandles
    else { throw TesseraError(.outOfRange) }
    // Each count word carries the reply's count below the buffer's room for
    // the request; the top bit of the last word asks for the wait.
    let byteRoom = UInt64(min(message.count, MessageEncoder.maximumBytes))
    let handleRoom = UInt64(min(handles.count, MessageEncoder.maximumHandles))
    let r = try call(
      TarwinCall.serviceReply, channel.raw, transaction, address(message.baseAddress),
      byteRoom << 32 | UInt64(responseBytes), address(handles.baseAddress),
      1 << 63 | handleRoom << 32 | UInt64(responseHandles))
    guard r.first != 0 else {
      return .ended(
        TesseraError(
          ErrorCode(rawValue: UInt32(truncatingIfNeeded: r.second)), subsystem: .kernel,
          detail: r.second >> 32))
    }
    return .request(
      ServiceRequest(
        transaction: r.first, bytes: Int(r.second >> 32), handles: Int(r.second & 0xFFFF_FFFF)))
  }
}

/// What `serviceReplyAndReceive` leaves a server with once its reply went
/// out.
public enum ServiceNext: Equatable, Sendable {
  /// The next call, in the buffers the reply was sent from.
  case request(ServiceRequest)
  /// No call was taken; the error says why the wait ended.
  case ended(TesseraError)
}

/// One call as `serviceReceive` delivered it.
public struct ServiceRequest: Equatable, Sendable {
  /// Never zero; pass it to `serviceReply`.
  public var transaction: UInt64
  public var bytes: Int
  public var handles: Int

  public init(transaction: UInt64, bytes: Int, handles: Int) {
    self.transaction = transaction
    self.bytes = bytes
    self.handles = handles
  }
}
