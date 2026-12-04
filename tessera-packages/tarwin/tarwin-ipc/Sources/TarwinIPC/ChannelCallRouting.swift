/// Routing decision for one syntactically transport-sized service channel
/// message arriving at an endpoint with outstanding asynchronous calls.
/// `matched` consumes the message as the call's reply. `expiredDiscarded`
/// means the deadline already won: the transaction is finished with Timeout
/// and this response is consumed with it rather than re-entering the channel.
/// Only bytes that never matched the expired transaction (or arrive after the
/// transaction is already gone) remain ordinary channel input.
public enum ChannelCallResponseRouting: Equatable {
  case ordinary
  case matched(PendingChannelCall)
  case expiredDiscarded(PendingChannelCall)
}

/// Inspect the service wire header before a server response is enqueued.
/// The caller must already have validated the transport-level handle list;
/// this helper additionally refuses to consume over-sized byte strings as
/// replies because they can never be one legal channel message. Transaction
/// removal still happens before provider-owned user-memory copying, so
/// cancellation, timeout and peer close have exactly one winner.
public func routeChannelCallResponse(
  bytes: UnsafeRawBufferPointer, calls: inout ChannelCallTable, at now: UInt64
) -> ChannelCallResponseRouting {
  guard bytes.count <= 65_536, let transaction = unsafe serviceResponseTransaction(bytes)
  else { return .ordinary }
  switch calls.matchResponse(transaction: transaction, now: now) {
  case .none: return .ordinary
  case .matched(let pending): return .matched(pending)
  case .expired(let pending): return .expiredDiscarded(pending)
  }
}
