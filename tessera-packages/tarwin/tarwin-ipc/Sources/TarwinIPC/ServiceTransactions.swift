/// One outstanding asynchronous Channel.call. The syscall provider owns the
/// response memory and handle-table side effects; this table is the bounded,
/// transaction-indexed matcher that decides which response belongs to it.
public struct PendingServiceCall: Equatable {
  public let transaction: UInt64
  public let deadline: UInt64
  public let port: UInt64
  public let key: UInt64
  public let context: UInt64

  public init(transaction: UInt64, deadline: UInt64, port: UInt64, key: UInt64, context: UInt64) {
    self.transaction = transaction
    self.deadline = deadline
    self.port = port
    self.key = key
    self.context = context
  }
}

/// Initialized fixed storage supplied by the channel owner. The internal
/// fields are mutable only inside TarwinIPC, so neither users nor the syscall
/// provider can forge a token or rewrite a live transaction.
public struct ServiceTransactionSlot {
  var generation: UInt32 = 0
  var active = false
  var transaction: UInt64 = 0
  var deadline: UInt64 = 0
  var port: UInt64 = 0
  var key: UInt64 = 0
  var context: UInt64 = 0

  public init() {}
}

public enum ServiceOpenResult: Equatable {
  case opened(UInt64)
  case invalidTransaction
  case duplicate
  case noSpace
  case expired
}

public enum ServiceMatch: Equatable {
  case none
  case matched(PendingServiceCall)
  case expired(PendingServiceCall)
}

/// Bounded per-endpoint asynchronous-call matcher. All scans are over the
/// caller-supplied fixed slot storage; there is no heap growth and no queued
/// response copy in the kernel. A transaction id of zero is never accepted:
/// the wire format reserves it for unsolicited events. Replies are matched
/// only by transaction, which is what lets calls complete out of order while
/// unrelated responses remain ordinary channel input.
public struct ServiceTransactionTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ServiceTransactionSlot>
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<ServiceTransactionSlot>) {
    guard slots.count != 0, slots.count <= 1024, slots.baseAddress != nil else { return nil }
    self.slots = slots
  }

  public var capacity: Int { slots.count }

  private func token(_ index: Int, generation: UInt32) -> UInt64 {
    UInt64(generation) << 32 | UInt64(UInt32(index))
  }

  private func snapshot(_ index: Int) -> PendingServiceCall {
    let slot = slots[index]
    return PendingServiceCall(
      transaction: slot.transaction, deadline: slot.deadline,
      port: slot.port, key: slot.key, context: slot.context)
  }

  private mutating func remove(_ index: Int) {
    slots[index].active = false
    slots[index].transaction = 0
    slots[index].deadline = 0
    slots[index].port = 0
    slots[index].key = 0
    slots[index].context = 0
    count -= 1
  }

  private func expired(_ index: Int, now: UInt64) -> Bool {
    slots[index].deadline != .max && now >= slots[index].deadline
  }

  /// Open after the request has been accepted by the channel. Duplicate live
  /// transaction ids are rejected because a reply cannot then be attributed
  /// unambiguously; the id space itself remains caller-controlled.
  public mutating func open(
    transaction: UInt64, deadline: UInt64, port: UInt64, key: UInt64, context: UInt64, now: UInt64
  ) -> ServiceOpenResult {
    guard transaction != 0 else { return .invalidTransaction }
    if deadline != .max && now >= deadline { return .expired }
    var free = -1
    for index in 0..<slots.count {
      if slots[index].active {
        if slots[index].transaction == transaction { return .duplicate }
      } else if free < 0 {
        free = index
      }
    }
    guard free >= 0 else { return .noSpace }
    var generation = slots[free].generation &+ 1
    if generation == 0 { generation = 1 }
    slots[free].generation = generation
    slots[free].active = true
    slots[free].transaction = transaction
    slots[free].deadline = deadline
    slots[free].port = port
    slots[free].key = key
    slots[free].context = context
    count += 1
    return .opened(token(free, generation: generation))
  }

  /// Take the call matched by a response. The operation is removed exactly
  /// once, before any user-memory copy or completion is attempted, so a close,
  /// timeout or cancellation racing under the outer channel lock cannot also
  /// complete it. If its deadline has already passed the response is not
  /// consumed as that call's reply.
  public mutating func match(transaction: UInt64, now: UInt64) -> ServiceMatch {
    guard transaction != 0 else { return .none }
    for index in 0..<slots.count where slots[index].active && slots[index].transaction == transaction {
      let call = snapshot(index)
      let wasExpired = expired(index, now: now)
      remove(index)
      return wasExpired ? .expired(call) : .matched(call)
    }
    return .none
  }

  /// Remove and return one expired call. The caller repeats this until nil;
  /// bounded repetition avoids allocating a list in the kernel.
  public mutating func takeExpired(now: UInt64) -> PendingServiceCall? {
    for index in 0..<slots.count where slots[index].active && expired(index, now: now) {
      let call = snapshot(index)
      remove(index)
      return call
    }
    return nil
  }

  /// Earliest deadline among live calls, used by the timer wheel. A full but
  /// bounded scan keeps the structure small; there is no unbounded ordering
  /// maintenance on the hot response path.
  public var nextDeadline: UInt64? {
    var result: UInt64?
    for index in 0..<slots.count where slots[index].active && slots[index].deadline != .max {
      let deadline = slots[index].deadline
      if result == nil || deadline < result! { result = deadline }
    }
    return result
  }

  /// Token cancellation is generation-checked. A stale token left over after
  /// its slot was reused cannot cancel a newer call.
  public mutating func cancel(token: UInt64) -> PendingServiceCall? {
    let index = Int(UInt32(truncatingIfNeeded: token))
    let generation = UInt32(truncatingIfNeeded: token >> 32)
    guard generation != 0, index < slots.count, slots[index].active,
      slots[index].generation == generation
    else { return nil }
    let call = snapshot(index)
    remove(index)
    return call
  }

  /// Port.cancel removes every operation with this port/key by repeatedly
  /// calling this method until nil. Removal of one at a time lets the caller
  /// deliver each required Cancelled completion without kernel allocation.
  public mutating func takeCancelled(port: UInt64, key: UInt64) -> PendingServiceCall? {
    for index in 0..<slots.count where slots[index].active && slots[index].port == port
      && slots[index].key == key
    {
      let call = snapshot(index)
      remove(index)
      return call
    }
    return nil
  }

  /// Peer close completes every outstanding call with PeerClosed. Repeat
  /// until nil; messages already queued on the channel remain independently
  /// readable according to the channel draining rules.
  public mutating func takePeerClosed() -> PendingServiceCall? {
    for index in 0..<slots.count where slots[index].active {
      let call = snapshot(index)
      remove(index)
      return call
    }
    return nil
  }
}

/// Return the transaction id when bytes have the service wire header's
/// RESPONSE bit set. The kernel only uses this to route a matching response;
/// nonmatching responses are still ordinary channel input, as Channel.call
/// requires. Unsolicited events use transaction zero and are never matched.
public func serviceResponseTransaction(_ bytes: UnsafeRawBufferPointer) -> UInt64? {
  guard bytes.count >= 24 else { return nil }
  var transaction: UInt64 = 0
  for index in 0..<8 {
    transaction |= UInt64(bytes[index]) << UInt64(index * 8)
  }
  guard transaction != 0 else { return nil }
  var flags: UInt32 = 0
  for index in 0..<4 {
    flags |= UInt32(bytes[16 + index]) << UInt32(index * 8)
  }
  return flags & 1 != 0 ? transaction : nil
}
