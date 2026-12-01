import TarwinIPC
import TarwinObject

/// Fixed storage for one synchronous call whose server is executing under a
/// donated scheduling context. A slot may hold a reservation while the direct
/// switch is attempted; installing the donation is therefore incapable of
/// failing for capacity or transaction duplication after the donation exists.
public struct ActiveServiceCallSlot<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  var service: UInt64 = 0
  var endpoint: UInt64 = 0
  var transaction: UInt64 = 0
  var generation: UInt32 = 0
  var call: DirectServiceCall<CPU>? = nil

  public init() {}
}

/// Move-only proof that one table slot is held for one not-yet-created call.
/// Consuming it in `abandon` or `install` makes stale-token reuse impossible
/// in kernel composition code.
public struct ActiveServiceCallReservation: ~Copyable {
  fileprivate let index: Int
  fileprivate let generation: UInt32
}

public enum ActiveServiceReservationResult: ~Copyable {
  case reserved(ActiveServiceCallReservation)
  case noSpace, duplicate, invalid
}

public enum ActiveServiceReply: Equatable {
  case replied
  case notFound
  /// The reply itself was malformed or could not be delivered. The donation
  /// remains live, so deadline, cancellation or a corrected later reply still
  /// has exactly one owner.
  case rejected
  /// Scheduler and table state disagree. This is an invariant failure of the
  /// composition, never a reason to deliver the reply twice.
  case inconsistent
}

public enum ActiveServiceCancel: Equatable {
  case none
  case cancelled(transaction: UInt64)
  case inconsistent
}

/// Bounded per-service-owner table of direct synchronous calls. The table is
/// the single exactly-once owner for reply, deadline and peer-close outcomes:
/// a successful outcome consumes its slot before user-visible completion work
/// is queued, and a failed scheduler revocation never discards the token.
/// Scans are over caller-supplied fixed storage; no outcome allocates.
public struct ActiveServiceCalls<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ActiveServiceCallSlot<CPU>>
  /// Occupied slots, including a reservation for the direct switch currently
  /// being attempted. The reservation is invisible to replies and cancellation.
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<ActiveServiceCallSlot<CPU>>) {
    guard slots.count != 0, slots.baseAddress != nil else { return nil }
    self.slots = slots
  }

  public var capacity: Int { slots.count }

  private static func live(_ state: ServiceState) -> Bool {
    state == .waiting || state == .serving
  }

  private mutating func clear(_ index: Int) {
    slots[index].service = 0
    slots[index].endpoint = 0
    slots[index].transaction = 0
    _ = slots[index].call.take()
    count -= 1
  }

  private func transactionInUse(service: UInt64, transaction: UInt64) -> Bool {
    for index in 0..<slots.count where slots[index].service == service
      && slots[index].transaction == transaction
    {
      return true
    }
    return false
  }

  private func indexOf(service: UInt64, transaction: UInt64) -> Int? {
    for index in 0..<slots.count where slots[index].service == service
      && slots[index].transaction == transaction && slots[index].call != nil
    {
      return index
    }
    return nil
  }

  private func valid(_ reservation: borrowing ActiveServiceCallReservation) -> Bool {
    slots.indices.contains(reservation.index)
      && slots[reservation.index].generation == reservation.generation
      && slots[reservation.index].service != 0 && slots[reservation.index].call == nil
  }

  /// Reserve capacity before attempting the direct switch. Transaction ids
  /// are unique among live and being-created calls of one Service object;
  /// otherwise a reply cannot be attributed unambiguously.
  public mutating func reserve(
    service: ServiceEnd, transaction: UInt64
  ) -> ActiveServiceReservationResult {
    guard service.service != 0, service.endpoint != 0, transaction != 0 else {
      return .invalid
    }
    guard !transactionInUse(service: service.service, transaction: transaction) else {
      return .duplicate
    }
    for index in 0..<slots.count where slots[index].service == 0 {
      var generation = slots[index].generation &+ 1
      if generation == 0 { generation = 1 }
      slots[index].generation = generation
      slots[index].service = service.service
      slots[index].endpoint = service.endpoint
      slots[index].transaction = transaction
      count += 1
      return .reserved(ActiveServiceCallReservation(index: index, generation: generation))
    }
    return .noSpace
  }

  /// Abandon a reservation after the direct switch was not consumed. This
  /// does not represent a cancelled call: no donation or message delivery
  /// exists yet.
  public mutating func abandon(_ reservation: consuming ActiveServiceCallReservation) {
    guard valid(reservation) else { preconditionFailure("stale service-call reservation") }
    clear(reservation.index)
  }

  /// Install the donation in its already reserved slot. Because reservation
  /// ownership is move-only, failure here is a kernel composition invariant,
  /// not a runtime capacity condition.
  public mutating func install(
    _ call: consuming DirectServiceCall<CPU>,
    reservation: consuming ActiveServiceCallReservation
  ) {
    guard valid(reservation), Self.live(call.state),
      slots[reservation.index].transaction == call.transaction
    else { preconditionFailure("service-call donation does not match its reservation") }
    slots[reservation.index].call = consume call
  }

  /// The server thread's reply. A channel-close or already-expired call is
  /// consumed even though the user-visible reply is not delivered; malformed
  /// reply input leaves a live call in place without publishing anything.
  public mutating func reply(
    service: ServiceEnd, transaction: UInt64, channel: borrowing ChannelPair,
    now: UInt64, cpu: inout CPU, message: ServiceMessage,
    sender: inout HandleTable, receiver: inout HandleTable, invalidate: (UInt64) -> Void
  ) -> ActiveServiceReply {
    guard service.bound(to: channel), transaction != 0,
      let index = indexOf(service: service.service, transaction: transaction),
      slots[index].call != nil
    else { return .notFound }
    let delivered = slots[index].call!.reply(
      transaction: transaction, channel: channel, now: now, cpu: &cpu,
      message: message, sender: &sender, receiver: &receiver, invalidate: invalidate)
    guard let state = slots[index].call?.state else { return .inconsistent }
    if delivered {
      clear(index)
      return .replied
    }
    if !Self.live(state) {
      clear(index)
    }
    return state == .serving ? .rejected : .notFound
  }

  /// Expire one due call. The owner repeats this until `.none`; returning one
  /// at a time lets it wake or complete callers without kernel allocation.
  public mutating func expireNext(now: UInt64, cpu: inout CPU) -> ActiveServiceCancel {
    for index in 0..<slots.count where slots[index].service != 0
      && slots[index].call != nil
    {
      guard let deadline = slots[index].call?.deadline,
        deadline != .max, now >= deadline
      else { continue }
      guard slots[index].call!.expire(now, cpu: &cpu) else { return .inconsistent }
      let transaction = slots[index].transaction
      clear(index)
      return .cancelled(transaction: transaction)
    }
    return .none
  }

  /// Cancel one outstanding call on a closed transport endpoint. The channel
  /// owner repeats this until `.none` while close processing holds its locks;
  /// each victim is then completed with PeerClosed exactly once.
  public mutating func cancelNextOnPeerClose(endpoint: UInt64, now: UInt64, cpu: inout CPU)
    -> ActiveServiceCancel
  {
    for index in 0..<slots.count where slots[index].endpoint == endpoint
      && slots[index].call != nil
    {
      guard slots[index].call!.cancel(peerClosed: true, now: now, cpu: &cpu) else {
        return .inconsistent
      }
      let transaction = slots[index].transaction
      clear(index)
      return .cancelled(transaction: transaction)
    }
    return .none
  }

  /// Cancel one call whose server thread is exiting without replying. This is
  /// not PeerClosed: the transport may remain usable for other server threads.
  public mutating func cancelNextForServer(_ thread: UInt64, now: UInt64, cpu: inout CPU)
    -> ActiveServiceCancel
  {
    for index in 0..<slots.count where slots[index].call?.server == thread
      && slots[index].call != nil
    {
      guard slots[index].call!.cancel(peerClosed: false, now: now, cpu: &cpu) else {
        return .inconsistent
      }
      let transaction = slots[index].transaction
      clear(index)
      return .cancelled(transaction: transaction)
    }
    return .none
  }

  public func contains(service: ServiceEnd, transaction: UInt64) -> Bool {
    indexOf(service: service.service, transaction: transaction) != nil
  }
}
