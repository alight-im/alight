import TarwinPower

/// One current thermal-pressure state offered to a System-channel subscriber.
/// The event itself carries only `level`; the remaining fields are the
/// producer's exact evidence of which evaluation and publication generation
/// that level came from.
public struct ThermalPressureNotice: Equatable {
  public let band: ThermalBand
  /// The same state as the LibTessera `ThermalLevel` UInt32.
  public let level: UInt32
  /// The broadcaster's publication generation. A subscriber that is sent a
  /// later generation never needs the earlier ones: pressure is state, not a
  /// journal of every transition.
  public let sequence: UInt64
  /// Boot-time nanoseconds at which the zone registry evaluation was made.
  public let evaluatedAt: UInt64
  /// Whether every applicable zone had fresh input for this state.
  public let complete: Bool

  public init(
    band: ThermalBand, sequence: UInt64, evaluatedAt: UInt64, complete: Bool
  ) {
    self.band = band
    level = thermalLevelNumber(band)
    self.sequence = sequence
    self.evaluatedAt = evaluatedAt
    self.complete = complete
  }
}

/// What a channel adapter did with one offered notice.
public enum ThermalPressureDelivery: UInt8, Equatable {
  /// The event was accepted by the channel.
  case delivered
  /// The channel is backpressured; keep the subscriber pending and try a
  /// later bounded batch. Only the newest state is ever retried.
  case waiting
  /// The channel is gone; retire the subscription without waiting for its
  /// process teardown pass.
  case gone
}

/// Counts from one bounded propagation batch.
public struct ThermalPressureBatch: Equatable {
  public internal(set) var attempted = 0
  public internal(set) var delivered = 0
  public internal(set) var waiting = 0
  public internal(set) var gone = 0
  /// How many whole publication generations were superseded before delivery.
  /// Pressure propagation coalesces them because the newest state is the only
  /// useful one.
  public internal(set) var coalesced: UInt64 = 0
  public internal(set) var remaining = 0

  public init() {}
}

/// What one publication did to the pending set.
public struct ThermalPressurePublication: Equatable {
  /// Whether the visible level changed and a publication generation was made.
  public let changed: Bool
  /// Subscribers newly added to the pending ring.
  public let newlyPending: Int
  /// All subscribers still pending after the publication.
  public let pending: Int
  public let sequence: UInt64

  public init(changed: Bool, newlyPending: Int, pending: Int, sequence: UInt64) {
    self.changed = changed
    self.newlyPending = newlyPending
    self.pending = pending
    self.sequence = sequence
  }
}

/// A live subscription, as an audit or test observes it.
public struct ThermalPressureSubscription: Equatable {
  public let id: UInt64
  public let owner: UInt64
  public let subscriber: UInt64
  public let seenSequence: UInt64
  public let pending: Bool

  public init(id: UInt64, owner: UInt64, subscriber: UInt64, seenSequence: UInt64, pending: Bool) {
    self.id = id
    self.owner = owner
    self.subscriber = subscriber
    self.seenSequence = seenSequence
    self.pending = pending
  }
}

public struct ThermalSubscriberSlot {
  fileprivate var generation: UInt64 = 0
  fileprivate var nextFree: Int = 0
  fileprivate var owner: UInt64 = 0
  fileprivate var subscriber: UInt64 = 0
  fileprivate var seenSequence: UInt64 = 0
  fileprivate var pendingSequence: UInt64 = 0
  fileprivate var activePrevious: Int = -1, activeNext: Int = -1
  fileprivate var pending = false
  fileprivate var pendingPrevious: Int = -1, pendingNext: Int = -1
  fileprivate var ownerPrevious: Int = -1, ownerNext: Int = -1
  fileprivate var subscriberPrevious: Int = -1, subscriberNext: Int = -1
  public init() {}
}

/// Fixed-capacity pressure fan-out to System-channel subscribers. The
/// registry knows subscribers only as opaque UInt64 channel identities; the
/// power/service composition owns the actual channels and supplies the send
/// closure to `drain`. Nothing allocates, sends or blocks inside publication.
///
/// Publication and delivery are deliberately separate. `publishChange` runs
/// where the thermal evaluation is serialized and only links subscribers into
/// a pending ring. `drain` runs where channel writes are allowed and offers
/// at most `limit` subscribers the newest state. Backpressured subscribers go
/// to the tail of the ring, transitions that happen before delivery coalesce,
/// and a channel reported gone is retired immediately. A subscriber registered
/// after the current state was published is considered caught up: it reads the
/// current state synchronously through Power.read, while this registry carries
/// only change events.
///
/// The caller serializes the whole broadcaster. Owner teardown follows owner
/// hash chains; subscriber lookup follows subscriber hash chains; delivery of
/// a bounded batch costs that batch rather than fixed capacity or publication
/// history.
@safe
public struct ThermalPressureBroadcaster: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ThermalSubscriberSlot>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  private let subscriberBuckets: UnsafeMutableBufferPointer<Int>
  private let stride: UInt64
  private var freeHead = -1
  private var activeHead = -1, activeTail = -1
  private var pendingHead = -1, pendingTail = -1
  public private(set) var count = 0
  public private(set) var pendingCount = 0
  public private(set) var sequence: UInt64 = 0
  public private(set) var currentBand: ThermalBand?
  public private(set) var currentEvaluatedAt: UInt64 = 0
  public private(set) var currentComplete = false
  public var limit: Int { unsafe slots.count }

  /// All three storage slices are caller-pinned for the broadcaster's life.
  /// The bucket tables are distinct power-of-two-sized slices initialized to
  /// -1; sizing them with the slot table keeps collision chains bounded as
  /// capacity grows.
  // Invariant: The caller of this `@unsafe` initializer vouches that all three
  // buffers are initialized, pinned for the broadcaster's lifetime and used by
  // nothing else. Every access below stays inside an index validated as a slot
  // or read from a link/bucket that was validated when linked; negative
  // sentinels are tested before use.
  @unsafe public init?(
    slots: UnsafeMutableBufferPointer<ThermalSubscriberSlot>,
    ownerBuckets: UnsafeMutableBufferPointer<Int>,
    subscriberBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard ownerBuckets.count > 0, ownerBuckets.count & (ownerBuckets.count - 1) == 0,
      subscriberBuckets.count > 0, subscriberBuckets.count & (subscriberBuckets.count - 1) == 0,
      unsafe ownerBuckets.baseAddress != subscriberBuckets.baseAddress
    else { return nil }
    for i in 0..<ownerBuckets.count where unsafe ownerBuckets[i] != -1 { return nil }
    for i in 0..<subscriberBuckets.count where unsafe subscriberBuckets[i] != -1 { return nil }
    for i in 0..<slots.count {
      guard unsafe slots[i].generation == 0, unsafe slots[i].nextFree == 0,
        unsafe slots[i].owner == 0, unsafe slots[i].subscriber == 0,
        unsafe slots[i].seenSequence == 0, unsafe slots[i].pendingSequence == 0,
        unsafe slots[i].activePrevious == -1, unsafe slots[i].activeNext == -1,
        unsafe !slots[i].pending,
        unsafe slots[i].pendingPrevious == -1, unsafe slots[i].pendingNext == -1,
        unsafe slots[i].ownerPrevious == -1, unsafe slots[i].ownerNext == -1,
        unsafe slots[i].subscriberPrevious == -1, unsafe slots[i].subscriberNext == -1
      else { return nil }
    }
    for i in 0..<slots.count {
      unsafe slots[i].generation = 1
      unsafe slots[i].nextFree = i + 1 < slots.count ? i + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    unsafe self.slots = unsafe slots
    unsafe self.ownerBuckets = unsafe ownerBuckets
    unsafe self.subscriberBuckets = unsafe subscriberBuckets
    stride = UInt64(slots.count)
  }

  /// SplitMix64-style final avalanche. Process and channel identifiers are
  /// not trusted to be dense or low-bit-random.
  private func mix(_ value: UInt64) -> UInt64 {
    var x = value
    x ^= x >> 30
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 27
    x &*= 0x94d0_49bb_1331_11eb
    x ^= x >> 31
    return x
  }

  private func ownerBucket(_ owner: UInt64) -> Int {
    Int(mix(owner) & UInt64(unsafe ownerBuckets.count - 1))
  }

  private func subscriberBucket(_ subscriber: UInt64) -> Int {
    Int(mix(subscriber) & UInt64(unsafe subscriberBuckets.count - 1))
  }

  private func makeID(slot: Int, generation: UInt64) -> UInt64? {
    let (base, overflow) = (generation - 1).multipliedReportingOverflow(by: stride)
    if overflow { return nil }
    let (id, addingOverflow) = base.addingReportingOverflow(UInt64(slot) + 1)
    return addingOverflow || id == 0 ? nil : id
  }

  private func decode(_ id: UInt64) -> (slot: Int, generation: UInt64)? {
    guard id != 0, stride != 0 else { return nil }
    let value = id - 1
    return (Int(value % stride), value / stride + 1)
  }

  private func liveSlot(_ id: UInt64) -> Int? {
    guard let decoded = decode(id), unsafe slots[decoded.slot].generation == decoded.generation,
      unsafe slots[decoded.slot].subscriber != 0
    else { return nil }
    return decoded.slot
  }

  private mutating func linkActive(_ slot: Int) {
    unsafe slots[slot].activePrevious = activeTail
    unsafe slots[slot].activeNext = -1
    if activeTail >= 0 {
      unsafe slots[activeTail].activeNext = slot
    } else {
      activeHead = slot
    }
    activeTail = slot
  }

  private mutating func unlinkActive(_ slot: Int) {
    let previous = unsafe slots[slot].activePrevious
    let next = unsafe slots[slot].activeNext
    if previous >= 0 {
      unsafe slots[previous].activeNext = next
    } else {
      activeHead = next
    }
    if next >= 0 {
      unsafe slots[next].activePrevious = previous
    } else {
      activeTail = previous
    }
    unsafe slots[slot].activePrevious = -1
    unsafe slots[slot].activeNext = -1
  }

  private mutating func linkOwner(_ slot: Int, owner: UInt64) {
    let bucket = ownerBucket(owner)
    unsafe slots[slot].ownerPrevious = -1
    unsafe slots[slot].ownerNext = unsafe ownerBuckets[bucket]
    if unsafe ownerBuckets[bucket] >= 0 { unsafe slots[ownerBuckets[bucket]].ownerPrevious = slot }
    unsafe ownerBuckets[bucket] = slot
  }

  private mutating func unlinkOwner(_ slot: Int, owner: UInt64) {
    let bucket = ownerBucket(owner)
    let previous = unsafe slots[slot].ownerPrevious
    let next = unsafe slots[slot].ownerNext
    if previous >= 0 {
      unsafe slots[previous].ownerNext = next
    } else {
      unsafe ownerBuckets[bucket] = next
    }
    if next >= 0 { unsafe slots[next].ownerPrevious = previous }
    unsafe slots[slot].ownerPrevious = -1
    unsafe slots[slot].ownerNext = -1
  }

  private mutating func linkSubscriber(_ slot: Int, subscriber: UInt64) {
    let bucket = subscriberBucket(subscriber)
    unsafe slots[slot].subscriberPrevious = -1
    unsafe slots[slot].subscriberNext = unsafe subscriberBuckets[bucket]
    if unsafe subscriberBuckets[bucket] >= 0 {
      unsafe slots[subscriberBuckets[bucket]].subscriberPrevious = slot
    }
    unsafe subscriberBuckets[bucket] = slot
  }

  private mutating func unlinkSubscriber(_ slot: Int, subscriber: UInt64) {
    let bucket = subscriberBucket(subscriber)
    let previous = unsafe slots[slot].subscriberPrevious
    let next = unsafe slots[slot].subscriberNext
    if previous >= 0 {
      unsafe slots[previous].subscriberNext = next
    } else {
      unsafe subscriberBuckets[bucket] = next
    }
    if next >= 0 { unsafe slots[next].subscriberPrevious = previous }
    unsafe slots[slot].subscriberPrevious = -1
    unsafe slots[slot].subscriberNext = -1
  }

  private mutating func linkPending(_ slot: Int) {
    unsafe slots[slot].pending = true
    unsafe slots[slot].pendingPrevious = pendingTail
    unsafe slots[slot].pendingNext = -1
    if pendingTail >= 0 {
      unsafe slots[pendingTail].pendingNext = slot
    } else {
      pendingHead = slot
    }
    pendingTail = slot
    pendingCount += 1
  }

  private mutating func unlinkPending(_ slot: Int) {
    guard unsafe slots[slot].pending else { return }
    let previous = unsafe slots[slot].pendingPrevious
    let next = unsafe slots[slot].pendingNext
    if previous >= 0 {
      unsafe slots[previous].pendingNext = next
    } else {
      pendingHead = next
    }
    if next >= 0 {
      unsafe slots[next].pendingPrevious = previous
    } else {
      pendingTail = previous
    }
    unsafe slots[slot].pending = false
    unsafe slots[slot].pendingPrevious = -1
    unsafe slots[slot].pendingNext = -1
    pendingCount -= 1
  }

  private func findSubscriber(_ subscriber: UInt64) -> Int? {
    var slot = unsafe subscriberBuckets[subscriberBucket(subscriber)]
    var visited = 0
    while slot >= 0 {
      guard unsafe slots.indices.contains(slot), visited <= count else { return nil }
      visited += 1
      if unsafe slots[slot].subscriber == subscriber { return slot }
      slot = unsafe slots[slot].subscriberNext
    }
    return nil
  }

  private mutating func retireSlot(_ slot: Int) {
    let owner = unsafe slots[slot].owner
    let subscriber = unsafe slots[slot].subscriber
    unlinkActive(slot)
    unlinkPending(slot)
    unlinkOwner(slot, owner: owner)
    unlinkSubscriber(slot, subscriber: subscriber)
    unsafe slots[slot].owner = 0
    unsafe slots[slot].subscriber = 0
    unsafe slots[slot].seenSequence = 0
    unsafe slots[slot].pendingSequence = 0
    if unsafe slots[slot].generation == UInt64.max {
      // Never recycle a generation that cannot advance; losing one fixed slot
      // after 2^64 uses is preferable to aliasing a channel subscription.
      unsafe slots[slot].generation = 0
      unsafe slots[slot].nextFree = -1
    } else {
      unsafe slots[slot].generation += 1
      unsafe slots[slot].nextFree = freeHead
      freeHead = slot
    }
    count -= 1
  }

  /// Register one System-channel subscriber. `owner` is the process or
  /// service authority whose teardown removes it; `subscriber` is the opaque
  /// channel identity handed to the send closure. Zero identifiers and a
  /// duplicate live subscriber are refused. The subscriber starts at the
  /// current publication generation: registration itself is not a change
  /// event, because Power.read is the synchronous source of the state already
  /// in force.
  public mutating func register(owner: UInt64, subscriber: UInt64) -> UInt64 {
    guard owner != 0, subscriber != 0, freeHead >= 0, findSubscriber(subscriber) == nil
    else { return 0 }
    while freeHead >= 0 {
      let slot = freeHead
      let generation = unsafe slots[slot].generation
      guard generation != 0, let id = makeID(slot: slot, generation: generation) else {
        unsafe slots[slot].generation = 0
        freeHead = unsafe slots[slot].nextFree
        unsafe slots[slot].nextFree = -1
        continue
      }
      freeHead = unsafe slots[slot].nextFree
      unsafe slots[slot].nextFree = -1
      unsafe slots[slot].owner = owner
      unsafe slots[slot].subscriber = subscriber
      unsafe slots[slot].seenSequence = sequence
      unsafe slots[slot].pendingSequence = sequence
      linkActive(slot)
      linkOwner(slot, owner: owner)
      linkSubscriber(slot, subscriber: subscriber)
      count += 1
      return id
    }
    return 0
  }

  /// Remove one subscription with the owner's authority. False for a stale
  /// generation, a missing slot or another owner.
  public mutating func unregister(owner: UInt64, id: UInt64) -> Bool {
    guard let slot = liveSlot(id), unsafe slots[slot].owner == owner else { return false }
    retireSlot(slot)
    return true
  }

  /// Remove every subscription owned by a dead process or restarted service.
  /// Cost follows that owner's bucket chain plus live collisions.
  public mutating func dropOwner(_ owner: UInt64) {
    var slot = unsafe ownerBuckets[ownerBucket(owner)]
    while slot >= 0 {
      let next = unsafe slots[slot].ownerNext
      if unsafe slots[slot].owner == owner { retireSlot(slot) }
      slot = next
    }
  }

  public func subscription(id: UInt64) -> ThermalPressureSubscription? {
    guard let slot = liveSlot(id) else { return nil }
    return ThermalPressureSubscription(
      id: id, owner: unsafe slots[slot].owner, subscriber: unsafe slots[slot].subscriber,
      seenSequence: unsafe slots[slot].seenSequence, pending: unsafe slots[slot].pending)
  }

  /// Audit every live subscription exactly once in registration order.
  /// Cost follows live subscriptions, never empty fixed capacity.
  public func forEachSubscription(_ yield: (ThermalPressureSubscription) -> Void) {
    var slot = activeHead
    while slot >= 0 {
      if unsafe slots[slot].subscriber != 0 {
        yield(
          ThermalPressureSubscription(
            id: makeID(slot: slot, generation: unsafe slots[slot].generation) ?? 0,
            owner: unsafe slots[slot].owner, subscriber: unsafe slots[slot].subscriber,
            seenSequence: unsafe slots[slot].seenSequence, pending: unsafe slots[slot].pending))
      }
      slot = unsafe slots[slot].activeNext
    }
  }

  /// The newest published state, nil before the first visible change.
  public var currentNotice: ThermalPressureNotice? {
    guard let band = currentBand else { return nil }
    return ThermalPressureNotice(
      band: band, sequence: sequence, evaluatedAt: currentEvaluatedAt,
      complete: currentComplete)
  }

  /// Link every live subscriber that is not already pending into the ring.
  /// The scan is proportional to the subscribers that must eventually receive
  /// this broadcast; no fixed empty capacity is visited.
  private mutating func markPending() -> Int {
    var added = 0
    var slot = activeHead
    while slot >= 0 {
      if unsafe !slots[slot].pending {
        unsafe slots[slot].pendingSequence = sequence
        linkPending(slot)
        added += 1
      }
      slot = unsafe slots[slot].activeNext
    }
    return added
  }

  /// Publish one visible band if it differs from the band already in force.
  /// `evaluatedAt` is the Boot time of the zone evaluation and `complete` is
  /// its freshness evidence. Returns the resulting publication; when `changed`
  /// is false no subscriber is woken for a state it already sees.
  ///
  /// The sequence saturates only after 2^64 visible transitions. Even at that
  /// unreachable point delivery remains ordered by the ring and the newest
  /// band; the sequence simply cannot distinguish further coalescing.
  @discardableResult
  public mutating func publishChange(
    band: ThermalBand, evaluatedAt: UInt64, complete: Bool
  ) -> ThermalPressurePublication {
    guard currentBand != band else {
      return ThermalPressurePublication(
        changed: false, newlyPending: 0, pending: pendingCount, sequence: sequence)
    }
    currentBand = band
    currentEvaluatedAt = evaluatedAt
    currentComplete = complete
    if sequence != UInt64.max { sequence += 1 }
    let added = markPending()
    return ThermalPressurePublication(
      changed: true, newlyPending: added, pending: pendingCount, sequence: sequence)
  }

  /// Publish the visible state of one zone evaluation. An incomplete
  /// evaluation is Critical even if a composed value crossing this boundary
  /// still carries a lesser band.
  @discardableResult
  public mutating func publishChange(
    evaluation: ThermalZoneEvaluation, evaluatedAt: UInt64
  ) -> ThermalPressurePublication {
    publishChange(
      band: thermalVisibleBand(evaluation), evaluatedAt: evaluatedAt,
      complete: evaluation.complete)
  }

  /// Offer the newest pressure state to at most `limit` pending subscribers.
  /// `send` must be bounded and non-sleeping in the caller's propagation
  /// context, and must not reenter the broadcaster. A `.waiting` answer moves
  /// the subscriber to the ring tail so one backpressured channel cannot
  /// starve the others; `.gone` retires it. Because the notice is formed when
  /// the subscriber is reached, intervening publications coalesce rather than
  /// queueing one message per transition.
  @discardableResult
  public mutating func drain(
    limit: Int,
    send: (_ subscriber: UInt64, _ notice: ThermalPressureNotice) -> ThermalPressureDelivery
  ) -> ThermalPressureBatch {
    var batch = ThermalPressureBatch()
    while batch.attempted < limit, pendingHead >= 0 {
      let slot = pendingHead
      unlinkPending(slot)
      guard let notice = currentNotice else { break }
      batch.attempted += 1
      if unsafe sequence > slots[slot].pendingSequence {
        batch.coalesced = unsafe batch.coalesced + sequence - slots[slot].pendingSequence
      }
      switch send(unsafe slots[slot].subscriber, notice) {
      case .delivered:
        unsafe slots[slot].seenSequence = sequence
        batch.delivered += 1
      case .waiting:
        linkPending(slot)
        batch.waiting += 1
      case .gone:
        retireSlot(slot)
        batch.gone += 1
      }
    }
    batch.remaining = pendingCount
    return batch
  }
}
