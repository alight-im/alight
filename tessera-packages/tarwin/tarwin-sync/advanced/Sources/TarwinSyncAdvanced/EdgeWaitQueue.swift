import Synchronization
import TarwinSync

private enum EdgeWaitState: UInt8 {
  case free = 0
  case queued = 1
  case woken = 2
  case ended = 3
  /// The wake completed and its owner consumed the completion. Only then may
  /// the fixed slot become another wait; before that point reusing it could
  /// erase evidence the owner or a losing timer has not yet observed.
  case consumed = 4
}

/// One scheduler-owned waiter slot of an edge-exact wait queue. The serial
/// makes a timeout or cancellation of an earlier use name no later use of the
/// same storage. `selector` is the waiter's bit-interest set for a matching
/// wake; unconditional FIFO wakes ignore it.
public struct EdgeWaitSleeper {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var state = EdgeWaitState.free.rawValue
  fileprivate var selector: UInt64 = 0
  fileprivate var snapshot: UInt64 = 0
  fileprivate var next = -1
  fileprivate var previous = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One use of one waiter slot. Tickets are values for the scheduler and timer
/// paths; user-visible ordering is decided entirely inside the queue gate.
public struct EdgeWaitTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public enum EdgeWaitPrepareResult: Equatable {
  /// The wait is queued and the scheduler owns the thread transition for this
  /// ticket. The sample was false twice: once before insertion and once after
  /// insertion while the queue was still private to the arming path.
  case queued(EdgeWaitTicket)
  /// The condition was already satisfied. The value is the condition's own
  /// snapshot at the satisfying sample; no sleeper was committed.
  case satisfied(UInt64)
  case full
  case invalid
}

public struct EdgeWake: Equatable, Sendable {
  public let ticket: EdgeWaitTicket
  public let thread: UInt64
  public let context: UInt64
  /// Evidence of the publication that satisfied the wait, frozen while the
  /// queue lock was held. A later clear or mutation is not part of the wake.
  public let snapshot: UInt64

  @_semantics("tarwin.context.any")
  public init(ticket: EdgeWaitTicket, thread: UInt64, context: UInt64, snapshot: UInt64) {
    self.ticket = ticket
    self.thread = thread
    self.context = context
    self.snapshot = snapshot
  }
}

public enum EdgeWaitTimedPrepareResult: Equatable {
  /// Same admission edge as `EdgeWaitPrepareResult.queued`: both condition
  /// samples were false and the deadline had not fired when the block became
  /// visible to timeout, cancellation and wake.
  case queued(EdgeWaitTicket)
  /// The condition won before commit. Its snapshot is the satisfying sample.
  case satisfied(UInt64)
  /// The deadline was already reached before insertion, or was reached before
  /// the insertion became a committed scheduler block. Any insertion made
  /// while racing the clock was retracted privately.
  case timeout
  case full
  case invalid
}

public enum EdgeWaitEnd: Equatable, Sendable {
  case timeout
  case cancelled
}

public enum EdgeWaitFinishResult: Equatable {
  /// The ticket was still queued; timeout or cancellation won the exactly-once
  /// race and removed it.
  case ended
  /// A wake publication had already won and its completion has not been
  /// consumed. The value is that publication's frozen snapshot; the late
  /// timeout or cancellation changes nothing.
  case alreadyWoken(UInt64)
  /// The ticket names no live wait of this queue any more: it is stale, was
  /// never valid here, or its wake completion was already consumed. A consumed
  /// wake is complete history, not evidence a late timer may act on.
  case stale
  case invalid
}

public enum EdgeWakeConsumeResult: Equatable, Sendable {
  /// This call consumed the unconsumed wake completion. The value is the
  /// publication evidence frozen at the winning wake. The slot becomes
  /// reusable only at this transition.
  case consumed(UInt64)
  /// The ticket is still queued, or it ended by timeout, cancellation or
  /// private retraction without a wake. Nothing was consumed.
  case notWoken
  /// The wake completion was already consumed. Repeating the consumption is
  /// harmless but carries no second notification or snapshot.
  case alreadyConsumed
  /// The ticket names no wait of this queue any more because its slot was
  /// re-armed after completion, or it was never valid here.
  case stale
  case invalid
}

/// FIFO blocking for a condition with the publication edges made explicit.
///
/// The primitive is allocation-free and fixed-capacity like `KernelWaitQueue`,
/// but its admission protocol is the two-phase edge rule a condition wait
/// needs when publication and queue insertion are composed through different
/// synchronization domains:
///
/// 1. the condition sample runs before insertion;
/// 2. the waiter is inserted privately;
/// 3. the sample runs again before the block is committed;
/// 4. a satisfying second sample retracts the private insertion and completes
///    locally, synthesizing no block/ready pair;
/// 5. once `.queued` is returned, exactly one of wake, timeout or cancellation
///    can win for that ticket.
///
/// Both samples run while the queue gate is held. A producer that stores its
/// condition before calling one of this queue's wake operations cannot both
/// pass the waiter and leave it asleep: either the wake's gate critical section
/// precedes admission and the sample observes the store, or admission precedes
/// the wake and the scan observes the waiter. The sample closure must be a
/// bounded, non-sleeping, non-locking examination of the condition. It may run
/// twice in one admission; because the second sample runs only when the first
/// was unsatisfied, an atomic consume-on-satisfied protocol such as parking's
/// token still cannot be consumed twice by one admission.
///
/// `wakeMatching` implements level-triggered bit-interest waiting: waiters
/// whose selector intersects the published bits complete, others remain queued
/// in their relative FIFO positions. The full publication word, not a later
/// resample, is frozen as every woken ticket's snapshot.
///
/// Wake removal is not the whole wake lifecycle. The scheduler readies the
/// owner during `wake`/`wakeMatching`, and the owner later calls
/// `consumeWake` when it has observed that completion. A woken slot remains
/// out of free storage between those two edges, so fixed capacity can become
/// full even with nothing queued; that is the price of never erasing an
/// unconsumed notification. Timeout, cancellation and private retraction need
/// no owner-side consumption and release their slots immediately.
///
/// The caller's bounded architecture `pause` shapes only contention on the
/// short queue gate. It never represents condition waiting, which is exact
/// admission followed by scheduler parking, never runs on an uncontended gate
/// fast path and cannot change FIFO or selector-match order because every
/// mutation still occurs only inside the gate. Interrupt forms run any lost
/// gate retry inside the caller's mask, so the closure remains bounded,
/// non-sleeping, non-faulting and non-allocating fixed work. Diagnostic wake
/// snapshots do not expose the hint.
public struct KernelEdgeWaitQueue: ~Copyable {
  private let gate = KernelSpinLock(class: .waitQueueState)
  private let sleepers: AdvancedPinnedSlab<EdgeWaitSleeper>
  private let head: AdvancedPinnedCell<Int>
  private let tail: AdvancedPinnedCell<Int>
  private let freeHead = Atomic<Int>(-1)
  private let queuedTotal = Atomic<Int>(0)

  /// All storage is the caller's and must outlive the queue. `sleepers` is the
  /// capacity; `head` and `tail` are one initialized cell each.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    sleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>,
    head: UnsafeMutablePointer<Int>,
    tail: UnsafeMutablePointer<Int>
  ) {
    guard let sleepers = unsafe AdvancedPinnedSlab(sleepers) else { return nil }
    let head = unsafe AdvancedPinnedCell(head)
    let tail = unsafe AdvancedPinnedCell(tail)
    head.pointee = -1
    tail.pointee = -1
    for i in sleepers.indices {
      sleepers[i] = EdgeWaitSleeper()
      sleepers[i].next = i + 1 == sleepers.count ? -1 : i + 1
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    freeHead.store(0, ordering: .relaxed)
  }

  @_semantics("tarwin.context.any")
  private func takeFreeSlot() -> Int? {
    while true {
      let slot = freeHead.load(ordering: .relaxed)
      guard slot != -1 else { return nil }
      freeHead.store(sleepers[slot].next, ordering: .relaxed)
      guard sleepers[slot].serial != .max else {
        // A serial exhausting its number space is retired rather than reused.
        // It is already off the free chain; later free slots remain usable.
        sleepers[slot].next = -1
        continue
      }
      sleepers[slot].serial &+= 1
      sleepers[slot].next = -1
      sleepers[slot].previous = -1
      return slot
    }
  }

  @_semantics("tarwin.context.any")
  private func append(_ slot: Int) {
    let oldTail = tail.pointee
    sleepers[slot].previous = oldTail
    sleepers[slot].next = -1
    if oldTail == -1 {
      head.pointee = slot
    } else {
      sleepers[oldTail].next = slot
    }
    tail.pointee = slot
    queuedTotal.store(queuedTotal.load(ordering: .relaxed) + 1, ordering: .relaxed)
  }

  /// Detach one queued slot and put it in `state`. The returned triple is the
  /// exact queued identity the caller publishes or completes; the ticket's
  /// serial remains in the slot until re-arming so a wake snapshot can still be
  /// proven against the ticket. Only completions that need no owner-side
  /// consumption return immediately to free storage. A woken slot deliberately
  /// stays outside the free chain until `consumeWake` publishes the owner-side
  /// completion edge; otherwise a capacity-constrained queue could re-arm the
  /// storage and erase the unconsumed wake.
  @_semantics("tarwin.context.any")
  private func detach(
    _ slot: Int, state: EdgeWaitState, releaseToFree: Bool
  ) -> (thread: UInt64, context: UInt64, serial: UInt64)? {
    guard sleepers.indices.contains(slot), sleepers[slot].state == EdgeWaitState.queued.rawValue
    else { return nil }
    let previous = sleepers[slot].previous
    let next = sleepers[slot].next
    if previous == -1 { head.pointee = next } else { sleepers[previous].next = next }
    if next == -1 { tail.pointee = previous } else { sleepers[next].previous = previous }
    let found = (sleepers[slot].thread, sleepers[slot].context, sleepers[slot].serial)
    sleepers[slot].thread = 0
    sleepers[slot].context = 0
    sleepers[slot].selector = 0
    sleepers[slot].state = state.rawValue
    sleepers[slot].previous = -1
    if releaseToFree {
      sleepers[slot].next = freeHead.load(ordering: .relaxed)
      freeHead.store(slot, ordering: .relaxed)
    } else {
      sleepers[slot].next = -1
    }
    queuedTotal.store(queuedTotal.load(ordering: .relaxed) - 1, ordering: .relaxed)
    return found
  }

  /// Return a completed slot to the free chain. The queue gate is already
  /// held; the atomics are publication for non-blocking diagnostic readers,
  /// not a second ownership protocol.
  @_semantics("tarwin.context.any")
  private func releaseCompletedSlot(_ slot: Int) {
    sleepers[slot].previous = -1
    sleepers[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
  }

  // Caller holds the gate. Run the two-phase admission edge exactly as the
  // public forms document it.
  @_semantics("tarwin.context.any")
  private borrowing func prepareLocked(
    thread: UInt64,
    context: UInt64,
    selector: UInt64,
    sample: () -> UInt64?
  ) -> EdgeWaitPrepareResult {
    if let first = sample() { return .satisfied(first) }
    guard let slot = takeFreeSlot() else { return .full }
    sleepers[slot].thread = thread
    sleepers[slot].context = context
    sleepers[slot].selector = selector
    sleepers[slot].snapshot = 0
    sleepers[slot].state = EdgeWaitState.queued.rawValue
    append(slot)

    if let second = sample() {
      // This insertion never became a committed scheduler block. Retraction
      // is private and intentionally produces no wake/ready event.
      _ = detach(slot, state: .ended, releaseToFree: true)
      sleepers[slot].snapshot = second
      return .satisfied(second)
    }
    return .queued(EdgeWaitTicket(slot: slot, serial: sleepers[slot].serial))
  }

  /// Admit a waiter unless the edge sample is already satisfied. `selector` is
  /// the bit-interest set used by `wakeMatching`; pass zero for a waiter used
  /// only through unconditional FIFO wake. Use `prepareInterrupts` instead
  /// where an interrupt context on the same CPU can enter this queue.
  @_semantics("tarwin.context.any")
  public borrowing func prepare(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    sample: () -> UInt64?
  ) -> EdgeWaitPrepareResult {
    guard thread != 0, context != 0 else { return .invalid }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return prepareLocked(thread: thread, context: context, selector: selector, sample: sample)
  }

  /// Interrupt-safe admission. `mask` runs before the queue gate is taken and
  /// the matching `restore` runs immediately after it is released. The two
  /// condition samples remain inside that one critical section, because the
  /// edge race is defined by gate order; they must obey the same bounded,
  /// non-sleeping and non-locking contract as in `prepare`.
  @_semantics("tarwin.context.any")
  public borrowing func prepareInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    sample: () -> UInt64?
  ) -> EdgeWaitPrepareResult {
    guard thread != 0, context != 0 else { return .invalid }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    defer { gate.unlockInterrupts(ticket, restore: restore) }
    return prepareLocked(thread: thread, context: context, selector: selector, sample: sample)
  }

  /// Admit a waiter with a monotonic-clock deadline. `deadline == UInt64.max`
  /// is the infinite deadline; otherwise `now() >= deadline` means the timeout
  /// edge has fired. The clock is sampled before insertion and again before
  /// commit, so a deadline that fires while the queue gate is held retracts
  /// the private insertion rather than manufacturing a queued ticket whose
  /// timer somehow completes before the scheduler has committed its block.
  ///
  /// Completion evidence has priority inside the commit critical section: the
  /// second condition sample runs before the second clock sample. Thus a
  /// satisfying publication observed there completes even if the clock has
  /// also reached the deadline; when both edges are already folded into one
  /// bounded arming section, reporting the satisfied condition is the safer
  /// edge than discarding it. If the deadline had already fired at the first
  /// clock sample, admission returns `.timeout` before insertion and never
  /// waits for a later publication.
  ///
  /// `now` must be bounded, non-sleeping and non-locking, and must be the
  /// same monotonic clock the scheduler's timer uses. Once `.queued` is
  /// returned, the timer uses `finish(_:as:)`; the queue gate then gives the
  /// usual exactly-once race against wake and cancellation.
  // Caller holds the gate. Run the timed two-phase admission edge exactly as
  // the public forms document it.
  @_semantics("tarwin.context.any")
  private borrowing func prepareTimedLocked(
    thread: UInt64,
    context: UInt64,
    selector: UInt64,
    deadline: UInt64,
    now: () -> UInt64,
    sample: () -> UInt64?
  ) -> EdgeWaitTimedPrepareResult {
    if let first = sample() { return .satisfied(first) }
    if deadline != .max, now() >= deadline { return .timeout }
    guard let slot = takeFreeSlot() else { return .full }
    sleepers[slot].thread = thread
    sleepers[slot].context = context
    sleepers[slot].selector = selector
    sleepers[slot].snapshot = 0
    sleepers[slot].state = EdgeWaitState.queued.rawValue
    append(slot)

    if let second = sample() {
      _ = detach(slot, state: .ended, releaseToFree: true)
      sleepers[slot].snapshot = second
      return .satisfied(second)
    }
    if deadline != .max, now() >= deadline {
      _ = detach(slot, state: .ended, releaseToFree: true)
      return .timeout
    }
    return .queued(EdgeWaitTicket(slot: slot, serial: sleepers[slot].serial))
  }

  /// Unmasked timed admission with the atomic insertion/deadline edge
  /// documented on the private gate-held implementation above. Use the
  /// interrupt-safe form when this queue is shared with interrupt context.
  @_semantics("tarwin.context.any")
  public borrowing func prepareTimed(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64,
    now: () -> UInt64,
    sample: () -> UInt64?
  ) -> EdgeWaitTimedPrepareResult {
    guard thread != 0, context != 0 else { return .invalid }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return prepareTimedLocked(
      thread: thread, context: context, selector: selector, deadline: deadline,
      now: now, sample: sample)
  }

  /// Interrupt-safe timed admission. Interrupts are masked before the queue
  /// gate is taken and restored immediately after it is released. The clock
  /// and condition samples remain inside the gate for the same atomic-edge
  /// reason as in `prepareTimed`; they must be bounded, non-sleeping and
  /// non-locking.
  @_semantics("tarwin.context.any")
  public borrowing func prepareTimedInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    now: () -> UInt64,
    sample: () -> UInt64?
  ) -> EdgeWaitTimedPrepareResult {
    guard thread != 0, context != 0 else { return .invalid }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    defer { gate.unlockInterrupts(ticket, restore: restore) }
    return prepareTimedLocked(
      thread: thread, context: context, selector: selector, deadline: deadline,
      now: now, sample: sample)
  }

  // Caller holds the gate. Remove up to `count` waiters in strict FIFO order
  // and publish each wake through `ready` before the gate is released.
  @_semantics("tarwin.context.any")
  private borrowing func wakeLocked(
    count: UInt32, snapshot: UInt64, ready: (EdgeWake) -> Void
  ) -> UInt32 {
    var woken: UInt32 = 0
    while woken < count, head.pointee != -1 {
      let slot = head.pointee
      guard let item = detach(slot, state: .woken, releaseToFree: false) else { break }
      sleepers[slot].snapshot = snapshot
      woken &+= 1
      ready(
        EdgeWake(
          ticket: EdgeWaitTicket(slot: slot, serial: item.serial),
          thread: item.thread, context: item.context, snapshot: snapshot))
    }
    return woken
  }

  /// Wake up to `count` waiters in strict FIFO order. Count zero is a valid
  /// no-op; `UInt32.max` is wake-all. `snapshot` is the publisher's evidence
  /// for the condition and is frozen into every completed ticket. Use
  /// `wakeInterrupts` instead where an interrupt context on the same CPU can
  /// enter this queue.
  @_semantics("tarwin.context.any")
  public borrowing func wake(
    pause: () -> Void = {},
    count: UInt32, snapshot: UInt64 = 0, ready: (EdgeWake) -> Void
  ) -> UInt32 {
    guard count != 0 else { return 0 }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return wakeLocked(count: count, snapshot: snapshot, ready: ready)
  }

  /// Interrupt-safe wake publication. The mask covers gate ownership and the
  /// exact FIFO removal/ready publication sequence; the ready callback has the
  /// same bounded non-sleeping contract as the unmasked form. Keeping the
  /// sequence inside one masked critical section preserves the publication
  /// edge against the same-CPU interrupt that could otherwise spin on the
  /// interrupted gate holder.
  @_semantics("tarwin.context.any")
  public borrowing func wakeInterrupts(
    pause: () -> Void = {},
    count: UInt32, snapshot: UInt64 = 0,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    ready: (EdgeWake) -> Void
  ) -> UInt32 {
    guard count != 0 else { return 0 }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    defer { gate.unlockInterrupts(ticket, restore: restore) }
    return wakeLocked(count: count, snapshot: snapshot, ready: ready)
  }

  // Caller holds the gate. Remove the matching waiters in their relative FIFO
  // order while leaving nonmatching waiters linked in place.
  @_semantics("tarwin.context.any")
  private borrowing func wakeMatchingLocked(
    count: UInt32, bits: UInt64, snapshot: UInt64, ready: (EdgeWake) -> Void
  ) -> UInt32 {
    var woken: UInt32 = 0
    var slot = head.pointee
    while slot != -1, woken < count {
      let next = sleepers[slot].next
      if sleepers[slot].selector & bits != 0 {
        if let item = detach(slot, state: .woken, releaseToFree: false) {
          sleepers[slot].snapshot = snapshot
          woken &+= 1
          ready(
            EdgeWake(
              ticket: EdgeWaitTicket(slot: slot, serial: item.serial),
              thread: item.thread, context: item.context, snapshot: snapshot))
        }
      }
      slot = next
    }
    return woken
  }

  /// Wake waiters whose admission selector intersects `bits`, preserving the
  /// relative FIFO order of the matching waiters and leaving nonmatching
  /// waiters in place. `snapshot` is the complete publication word that held
  /// `bits`, so a later change cannot erase the evidence that completed the
  /// wait. A zero bit set matches nobody. Use `wakeMatchingInterrupts`
  /// instead where an interrupt context on the same CPU can enter this queue.
  @_semantics("tarwin.context.any")
  public borrowing func wakeMatching(
    pause: () -> Void = {},
    count: UInt32, bits: UInt64, snapshot: UInt64, ready: (EdgeWake) -> Void
  ) -> UInt32 {
    guard count != 0, bits != 0 else { return 0 }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return wakeMatchingLocked(count: count, bits: bits, snapshot: snapshot, ready: ready)
  }

  /// Interrupt-safe selective wake publication. The sequence fast path does
  /// not exist for an edge queue: matching and removal are serialized through
  /// the gate, so the entire bounded scan/publication operation is masked
  /// when the queue is shared with interrupt context.
  @_semantics("tarwin.context.any")
  public borrowing func wakeMatchingInterrupts(
    pause: () -> Void = {},
    count: UInt32, bits: UInt64, snapshot: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    ready: (EdgeWake) -> Void
  ) -> UInt32 {
    guard count != 0, bits != 0 else { return 0 }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    defer { gate.unlockInterrupts(ticket, restore: restore) }
    return wakeMatchingLocked(count: count, bits: bits, snapshot: snapshot, ready: ready)
  }

  /// Consume the owner-side completion of a wake. Wake removal and this
  /// consumption are separate edges because the scheduler first readies the
  /// owner and the owner later establishes that it has observed the wake. The
  /// fixed slot is not reusable between those edges; that is what keeps a
  /// capacity-constrained queue from erasing completion evidence underneath a
  /// woken owner or a losing timer. The gate makes the consumption idempotent:
  /// a repeated call reports `.alreadyConsumed`, never a second notification.
  // Caller holds the gate. Consume the owner-side completion edge exactly
  // once and only then release the fixed slot for re-arming.
  @_semantics("tarwin.context.any")
  private borrowing func consumeWakeLocked(_ ticket: EdgeWaitTicket) -> EdgeWakeConsumeResult {
    guard sleepers[ticket.slot].serial == ticket.serial else { return .stale }
    switch sleepers[ticket.slot].state {
    case EdgeWaitState.woken.rawValue:
      let snapshot = sleepers[ticket.slot].snapshot
      sleepers[ticket.slot].state = EdgeWaitState.consumed.rawValue
      releaseCompletedSlot(ticket.slot)
      return .consumed(snapshot)
    case EdgeWaitState.consumed.rawValue:
      return .alreadyConsumed
    case EdgeWaitState.queued.rawValue, EdgeWaitState.ended.rawValue:
      return .notWoken
    default:
      return .stale
    }
  }

  /// Unmasked owner-side wake consumption with the exact completion and
  /// fixed-slot ownership contract documented above. Use the interrupt-safe
  /// form when this queue is shared with interrupt context.
  @_semantics("tarwin.context.any")
  public borrowing func consumeWake(
    pause: () -> Void = {}, _ ticket: EdgeWaitTicket
  ) -> EdgeWakeConsumeResult {
    guard sleepers.indices.contains(ticket.slot) else { return .invalid }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return consumeWakeLocked(ticket)
  }

  /// Interrupt-safe owner-side wake consumption. The exact token is restored
  /// as soon as the fixed-slot state transition and free-chain publication
  /// are complete.
  @_semantics("tarwin.context.any")
  public borrowing func consumeWakeInterrupts(
    pause: () -> Void = {},
    _ ticket: EdgeWaitTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> EdgeWakeConsumeResult {
    guard sleepers.indices.contains(ticket.slot) else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    defer { gate.unlockInterrupts(interruptTicket, restore: restore) }
    return consumeWakeLocked(ticket)
  }

  /// Resolve a timeout or cancellation against the exact ticket. The queue
  /// gate is the linearization point with wake: whichever side removes the
  /// queued slot owns the outcome.
  // Caller holds the gate. Linearize timeout or cancellation against wake:
  // whichever side removes the queued slot owns the outcome.
  @_semantics("tarwin.context.any")
  private borrowing func finishLocked(_ ticket: EdgeWaitTicket) -> EdgeWaitFinishResult {
    guard sleepers[ticket.slot].serial == ticket.serial else { return .stale }
    switch sleepers[ticket.slot].state {
    case EdgeWaitState.queued.rawValue:
      guard detach(ticket.slot, state: .ended, releaseToFree: true) != nil else { return .stale }
      return .ended
    case EdgeWaitState.woken.rawValue:
      return .alreadyWoken(sleepers[ticket.slot].snapshot)
    default:
      return .stale
    }
  }

  /// Unmasked timeout or cancellation. The queue gate is the exactly-once
  /// linearization point against wake publication described above. Use the
  /// interrupt-safe form when this queue is shared with interrupt context.
  @_semantics("tarwin.context.any")
  public borrowing func finish(
    pause: () -> Void = {}, _ ticket: EdgeWaitTicket, as end: EdgeWaitEnd
  ) -> EdgeWaitFinishResult {
    guard sleepers.indices.contains(ticket.slot) else { return .invalid }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return finishLocked(ticket)
  }

  /// Interrupt-safe timeout or cancellation. The mask is held only through
  /// the gate linearization and bounded slot retraction; no scheduler wakeup
  /// or memory reclamation is added to the masked section.
  @_semantics("tarwin.context.any")
  public borrowing func finishInterrupts(
    pause: () -> Void = {},
    _ ticket: EdgeWaitTicket, as end: EdgeWaitEnd,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> EdgeWaitFinishResult {
    guard sleepers.indices.contains(ticket.slot) else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    defer { gate.unlockInterrupts(interruptTicket, restore: restore) }
    return finishLocked(ticket)
  }

  /// The frozen publication evidence of a ticket whose wake completion has
  /// not been consumed. Nil means the ticket is stale, still queued, ended
  /// without a wake, already consumed, or its slot has since been re-armed;
  /// callers must not substitute a later sample.
  // Caller holds the gate. Read only the frozen publication evidence of an
  // unconsumed wake, never a later condition sample.
  @_semantics("tarwin.context.any")
  private borrowing func wakeSnapshotLocked(_ ticket: EdgeWaitTicket) -> UInt64? {
    guard sleepers[ticket.slot].serial == ticket.serial,
      sleepers[ticket.slot].state == EdgeWaitState.woken.rawValue
    else { return nil }
    return sleepers[ticket.slot].snapshot
  }

  /// Unmasked read of a wake's frozen publication evidence under the queue
  /// gate. Use the interrupt-safe form when this queue is shared with
  /// interrupt context.
  @_semantics("tarwin.context.any")
  public borrowing func wakeSnapshot(_ ticket: EdgeWaitTicket) -> UInt64? {
    guard sleepers.indices.contains(ticket.slot) else { return nil }
    gate.lock()
    defer { gate.unlock() }
    return wakeSnapshotLocked(ticket)
  }

  /// Interrupt-safe wake-evidence read. The exact frozen snapshot remains
  /// serialized with timeout, cancellation, owner consumption and re-arming.
  @_semantics("tarwin.context.any")
  public borrowing func wakeSnapshotInterrupts(
    _ ticket: EdgeWaitTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> UInt64? {
    guard sleepers.indices.contains(ticket.slot) else { return nil }
    let interruptTicket = gate.lockInterrupts(mask: mask)
    defer { gate.unlockInterrupts(interruptTicket, restore: restore) }
    return wakeSnapshotLocked(ticket)
  }

  /// Immutable number of fixed waiter slots supplied at initialization.
  /// Compositions use this shape to size parallel per-slot evidence storage;
  /// occupancy remains `queuedCount`'s separate live answer.
  @_semantics("tarwin.context.any")
  public borrowing func capacity() -> Int {
    sleepers.count
  }

  @_semantics("tarwin.context.any")
  public borrowing func queuedCount() -> Int {
    queuedTotal.load(ordering: .acquiring)
  }
}
