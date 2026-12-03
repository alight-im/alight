import Synchronization

/// One CPU's reader counters for an `EpochDomain` (Tarwin §15.1). Each slot
/// is 128 bytes, so the counters of two slots never share a 64-byte cache
/// line whatever the storage's alignment; storage aligned to 128 bytes also
/// keeps them apart on CPUs with 128-byte lines.
public struct EpochReaderSlot: ~Copyable, Sendable {
  fileprivate let even = Atomic<UInt64>(0)
  fileprivate let odd = Atomic<UInt64>(0)
  private let padding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Remove a batch from publication before starting its grace period.
/// Retirements after the flip belong to a later batch.
///
/// Readers count themselves in the slot of the CPU they entered on, so two
/// CPUs resolving handles never write the same cache line and a read costs
/// the same on one CPU as on 4,096. A grace period ends when every slot's
/// counter for the flipped bank is zero: every CPU has left the epochs that
/// could see the batch.
///
/// The slot index only spreads contention. A reader leaves through the slot
/// it entered, the counters are atomic, and an index beyond the slot count is
/// reduced into it, so a reader that is preempted, migrated or interrupted by
/// a nested reader on the same slot stays exact.
public struct EpochDomain: ~Copyable, @unchecked Sendable {
  // Bit zero: grace period in flight. Bit one: current reader bank.
  private let state = Atomic<UInt64>(0)
  private let slots: PinnedSlab<EpochReaderSlot>

  /// `slots` is initialized, pinned storage with one slot per CPU that may
  /// read. It stays valid, and no slot is deinitialized, until the domain is
  /// gone and every reader has left.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(slots: UnsafeMutableBufferPointer<EpochReaderSlot>) {
    guard let slots = unsafe PinnedSlab(slots) else { return nil }
    self.slots = slots
  }

  public var slotCount: Int {
    @_semantics("tarwin.context.any") get { slots.count }
  }

  @_semantics("tarwin.context.any")
  public borrowing func withRead<R: ~Copyable>(slot: Int, _ body: () -> R) -> R {
    // The slab is non-empty and the index is reduced into it.
    let own = Int(UInt(bitPattern: slot) % UInt(slots.count))
    while true {
      let epoch = state.load(ordering: .sequentiallyConsistent) >> 1
      if epoch & 1 == 0 {
        slots[own].even.wrappingAdd(1, ordering: .sequentiallyConsistent)
        defer { slots[own].even.wrappingSubtract(1, ordering: .sequentiallyConsistent) }
        if state.load(ordering: .sequentiallyConsistent) >> 1 == epoch { return body() }
      } else {
        slots[own].odd.wrappingAdd(1, ordering: .sequentiallyConsistent)
        defer { slots[own].odd.wrappingSubtract(1, ordering: .sequentiallyConsistent) }
        if state.load(ordering: .sequentiallyConsistent) >> 1 == epoch { return body() }
      }
    }
  }

  /// A successful caller owns the ticket for this batch. If another
  /// period is in flight, keep the batch unpublished and retry later.
  @_semantics("tarwin.context.any")
  public borrowing func beginGracePeriod() -> UInt64? {
    let before = state.load(ordering: .sequentiallyConsistent)
    guard before & 1 == 0, before <= UInt64.max - 3 else { return nil }
    let ticket = before + 3
    return state.compareExchange(
      expected: before, desired: ticket, ordering: .sequentiallyConsistent
    ).exchanged ? ticket : nil
  }

  /// True exactly once for a given batch, and only after all readers that
  /// might have observed it have exited. New readers do not delay it.
  ///
  /// The scan is one load per slot. It is sound without a snapshot: a reader
  /// that validated in the flipped bank incremented its slot before the flip,
  /// so this scan, which starts after the flip, sees it until it leaves; a
  /// reader that increments the flipped bank later fails its recheck and
  /// retreats without running its body.
  @_semantics("tarwin.context.any")
  public borrowing func finishGracePeriod(_ ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, state.load(ordering: .sequentiallyConsistent) == ticket else {
      return false
    }
    let flippedEven = ticket & 2 != 0
    for i in 0..<slots.count {
      let readers =
        flippedEven
        ? slots[i].even.load(ordering: .sequentiallyConsistent)
        : slots[i].odd.load(ordering: .sequentiallyConsistent)
      if readers != 0 { return false }
    }
    return state.compareExchange(
      expected: ticket, desired: ticket - 1, ordering: .sequentiallyConsistent
    ).exchanged
  }
}
