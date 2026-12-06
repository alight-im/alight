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

/// One participant slot still inside the epoch bank a grace period is
/// waiting on. `readers` is the exact nested-read count observed in that
/// slot during the diagnostic scan; it is evidence at that scan edge, not a
/// promise that the reader remains inside afterwards.
public struct EpochReaderLag: Equatable, Sendable {
  public let slot: Int
  public let readers: UInt64

  @_semantics("tarwin.context.any")
  public init(slot: Int, readers: UInt64) {
    self.slot = slot
    self.readers = readers
  }
}

/// Result of scanning the reader slots that can still pin one grace-period
/// ticket. `notActive` means the ticket is malformed, already completed or
/// not the domain's current in-flight ticket; it is deliberately distinct
/// from an active scan that happens to find no lagging slot. `.complete`
/// means every slot was inspected exactly once, whether or not any reader
/// was present.
public enum EpochLagScan: Equatable, Sendable {
  case notActive
  case complete(laggingSlots: Int, readers: UInt64)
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

  /// Scan the slots whose readers can still pin `ticket`, reporting every
  /// nonzero slot through `visit` in slot order. This is diagnostic work,
  /// deliberately outside the reader and writer fast paths: it costs one
  /// scan of the participant slots and allocates nothing. A ticket that is
  /// malformed or no longer the active grace period returns `.notActive` so
  /// callers do not mistake a completed or superseded epoch for evidence
  /// about current readers.
  ///
  /// The scan need not be atomic with respect to readers entering newer
  /// banks. A reader found in the flipped bank either was already there and
  /// genuinely pins the ticket, or is one whose recheck is about to retreat;
  /// either answer is conservative evidence at this scan edge. The active
  /// ticket check uses the same total order as grace completion, so a scan
  /// that completes against the live ticket cannot describe a batch that has
  /// already been reclaimed.
  @_semantics("tarwin.context.any")
  public borrowing func scanLaggingReaders(
    ticket: UInt64,
    visit: (EpochReaderLag) -> Void = { _ in }
  ) -> EpochLagScan {
    guard ticket & 1 == 1, state.load(ordering: .sequentiallyConsistent) == ticket else {
      return .notActive
    }
    let flippedEven = ticket & 2 != 0
    var laggingSlots = 0
    var readersTotal: UInt64 = 0
    for i in 0..<slots.count {
      let readers =
        flippedEven
        ? slots[i].even.load(ordering: .sequentiallyConsistent)
        : slots[i].odd.load(ordering: .sequentiallyConsistent)
      guard readers != 0 else { continue }
      laggingSlots += 1
      readersTotal &+= readers
      visit(EpochReaderLag(slot: i, readers: readers))
    }
    // A grace ticket cannot become active again after completing without
    // wrapping the domain's entire ticket space, so this post-scan recheck
    // proves that completion did not interleave with the evidence above.
    guard state.load(ordering: .sequentiallyConsistent) == ticket else { return .notActive }
    return .complete(laggingSlots: laggingSlots, readers: readersTotal)
  }
}
