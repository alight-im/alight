import TarwinIPCChannels
import TarwinObject

/// Access to the real channel pair and source handle table underneath one
/// startup write. The implementation supplies both already serialized in the
/// composition's lock order, together with the non-reentrant invalidate,
/// retire and object-notification continuations used by that composition.
///
/// The bootstrap peer this writes through is exclusively owned and
/// unpublished until the startup message is committed, and the boot chain is
/// serialized. `reserve` therefore needs no separate queue mutation: no other
/// writer can consume the room between the reservation and its publish or
/// withdrawal. Using this adapter for a published or concurrently written
/// channel violates that ownership contract.
public protocol StartupChannelWriteOwner {
  mutating func withStartupWrite<R>(
    _ body: (
      inout ChannelPair,
      inout HandleTable,
      (UInt64) -> Void,
      (UnsafePointer<ObjectHeader>) -> Void,
      (UnsafePointer<ObjectHeader>) -> Void
    ) -> R
  ) -> R
}

/// Reservation proof for one exclusively owned startup write. The queue was
/// able to take exactly this shape when it was made; the ownership contract
/// above keeps that proof valid until publication or withdrawal.
public struct StartupChannelReservation: Equatable {
  public let byteCount: Int
  public let handleCount: Int

  public init(byteCount: Int, handleCount: Int) {
    self.byteCount = byteCount
    self.handleCount = handleCount
  }
}

/// The production `StartupWriteTransport` over Tarwin's channel machinery.
/// It adapts the boot-service startup plan to a real `ChannelPair` and source
/// `HandleTable` without inventing a second message format or handle-moving
/// path: publication is the channel's kernel-authority write, with the same
/// bounded queue, exact batch movement, signal publication and deferred
/// object retirement as every other channel send.
public struct StartupChannelWrite<Owner: StartupChannelWriteOwner>: StartupWriteTransport {
  public typealias Reservation = StartupChannelReservation

  public var owner: Owner
  public var end: ChannelEnd

  public init(owner: Owner, end: ChannelEnd) {
    self.owner = owner
    self.end = end
  }

  public mutating func reserve(
    byteCount: Int, handles: UnsafeBufferPointer<UInt64>
  ) -> StartupChannelReservation? {
    let room = unsafe owner.withStartupWrite { pair, _, _, _, _ in
      pair.canSendStartup(from: end, byteCount: byteCount, handleCount: handles.count)
    }
    guard room else { return nil }
    return StartupChannelReservation(byteCount: byteCount, handleCount: handles.count)
  }

  /// Nothing was moved or mutated when the reservation was made, so
  /// withdrawal is exactly nothing. The token is consumed by value as proof
  /// that the caller cannot withdraw the same reservation twice usefully.
  public mutating func withdraw(_ reservation: StartupChannelReservation) {}

  public mutating func publish(
    _ reservation: StartupChannelReservation,
    bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>
  ) {
    precondition(
      reservation.byteCount == bytes.count && reservation.handleCount == handles.count,
      "startup publication shape differs from its reservation")
    let result = unsafe owner.withStartupWrite { pair, table, invalidate, retire, notify in
      unsafe pair.sendKernelStartup(
        from: end, bytes, names: handles, table: &table,
        invalidate: invalidate, retire: retire, notify: notify)
    }
    // The plan preflights authority and the exclusive bootstrap end cannot
    // change under a held reservation. A failure here is therefore a broken
    // transport owner or lock-order invariant, not a user-visible outcome.
    precondition(result == .ok, "reserved startup write failed during publication")
  }
}
