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
  /// the receiver, and on failure the kernel has closed them, so the caller
  /// must not use them again either way.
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
}
