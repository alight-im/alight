import TarwinIPC
import TarwinObject

/// Copy-only admission checker used by compositions that have not enabled the
/// large-message page-transfer path. A copy-on-write message on such a pair is
/// an invariant failure, exactly as it is for the ordinary channel receive.
struct NoServicePageTransfers: ChannelPageTransfers {
  var pageSize: UInt64 { 0 }
  func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .internalFailure
  }
  func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  func releaseCopyOnWrite(_ token: UInt64) {
    preconditionFailure("copy-on-write service request without its transfer owner")
  }
}

/// The outcome of draining one queued service request from a channel FIFO
/// in `Service.receive`. The admission is atomic under the pair lock: either
/// one well-formed nonzero-transaction request is consumed, or the queue
/// head is left exactly as it was for an ordinary `Channel.read`.
public enum ServiceQueuedReceiveResult: Equatable {
  /// One well-formed nonzero-transaction service request was dequeued. The
  /// transaction is decoded from the request header and is the exact id the
  /// server must quote in its reply.
  case received(transaction: UInt64)
  /// The queue head is not a service request. It remains queued with all of
  /// its handles so ordinary Channel.read semantics stay intact.
  case ordinaryMessage
  /// No service request was consumed for the ordinary channel reason carried
  /// here. This case never carries `.ok`.
  case unavailable(ChannelStatus)
}

/// Queued half of Service.receive. Direct donations deliver into a parked
/// server's per-thread area, but an oversized request or one submitted while
/// no server was parked belongs to the ordered channel FIFO. When the server
/// drains that FIFO it must distinguish request-shaped traffic from ordinary
/// channel input without consuming the latter; `ChannelPair.receiveIfValid`
/// supplies that atomic admission point while the pair lock is held.
public enum ServiceQueuedReceiver {
  private static func wireWord(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
    return value
  }

  private static func requestAdmission(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count >= 24 else { return false }
    let transaction = unsafe wireWord(bytes, at: 0)
    let flags = unsafe UInt32(bytes[16]) | UInt32(bytes[17]) << 8 | UInt32(bytes[18]) << 16
      | UInt32(bytes[19]) << 24
    return transaction != 0 && flags & 7 == 0
  }

  /// Receive one queued request for a bound service endpoint. Buffers and the
  /// receiver handle table are those of the server process and must already be
  /// pinned by composition. Malformed or response-shaped input remains queued
  /// for Channel.read instead of being silently destroyed.
  public static func receive<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, pair: inout ChannelPair,
    into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, table: inout HandleTable,
    size: inout ChannelSize, transfers: inout Transfers,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ServiceQueuedReceiveResult {
    precondition(service.bound(to: pair), "service receive used an unbound endpoint witness")
    let (status, admitted) = unsafe pair.receiveIfValid(
      at: service.end, into: bytes, names: names, table: &table, size: &size,
      transfers: &transfers, validate: unsafe requestAdmission, notify: unsafe notify)
    guard status == .ok else { return .unavailable(status) }
    guard admitted else { return .ordinaryMessage }
    return unsafe .received(transaction: wireWord(UnsafeRawBufferPointer(bytes), at: 0))
  }

  /// Copy-only convenience for pairs whose composition never enabled the
  /// copy-on-write channel path.
  public static func receive(
    service: ServiceEnd, pair: inout ChannelPair,
    into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, table: inout HandleTable,
    size: inout ChannelSize,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ServiceQueuedReceiveResult {
    var none = NoServicePageTransfers()
    return unsafe receive(
      service: service, pair: &pair, into: bytes, names: names, table: &table,
      size: &size, transfers: &none, notify: notify)
  }
}
