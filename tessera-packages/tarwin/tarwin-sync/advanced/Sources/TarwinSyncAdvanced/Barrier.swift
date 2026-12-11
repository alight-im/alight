import TarwinSync

/// Reusable barrier state pinned beside a `KernelBarrier` by its caller.
///
/// `generation` is the generation currently collecting arrivals. Generation
/// zero is the first generation; completion advances this word before any
/// wake evidence is published. `arrived` counts the committed non-final
/// arrivals of the current generation. Because every such arrival is queued
/// until its generation completes, the count is exact dependency evidence
/// rather than a statistical sample.
public struct KernelBarrierState {
  fileprivate var generation: UInt64 = 0
  fileprivate var parties: UInt64 = 0
  fileprivate var arrived: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One committed barrier arrival. The wrapped wait-queue ticket is private so
/// a composition cannot bypass the barrier's generation/count gate and cancel
/// directly against the embedded queue.
public struct BarrierTicket: Equatable, Sendable {
  /// Fixed waiter slot occupied by this use. The slot is diagnostic evidence
  /// only; the wrapped serial decides whether cancellation is still exact.
  public let slot: Int
  /// Exact wait-queue ticket carried inside the module to the scheduler
  /// boundary. Keeping it out of the public surface prevents a composition
  /// from bypassing the barrier's generation/count gate and cancelling
  /// directly against the embedded queue.
  let wait: WaitTicket

  @_semantics("tarwin.context.any")
  fileprivate init(_ wait: WaitTicket) {
    self.slot = wait.slot
    self.wait = wait
  }
}

/// Result of one nonblocking barrier arrival.
public enum BarrierArriveResult: Equatable {
  /// This arrival completed the named generation. The caller continues
  /// immediately; `releases` is the number of already queued participants
  /// whose release evidence was published in FIFO order.
  case completed(generation: UInt64, releases: UInt32)
  /// The arrival is committed and occupies fixed FIFO storage until its
  /// generation completes or timeout/cancellation retracts it.
  case queued(BarrierTicket)
  /// Fixed waiter storage had no slot even though initialization proved the
  /// capacity invariant. This is defensive corruption evidence rather than a
  /// state a well-formed pinned barrier can reach; the arrival was not counted.
  case full
  /// The thread identifier was zero.
  case invalid
}

/// Gate-consistent diagnostic snapshot of one reusable barrier.
///
/// `generation` is the generation currently collecting arrivals, `parties`
/// the exact number required to complete it, `arrived` the committed count
/// and `queued` the number of those arrivals presently occupying waiter
/// storage. In a well-formed barrier `arrived == queued`: a completing
/// arrival never queues and reset happens in the same gate as completion.
public struct KernelBarrierSnapshot: Equatable, Sendable {
  public let generation: UInt64
  public let parties: UInt64
  public let arrived: UInt64
  public let queued: Int

  @_semantics("tarwin.context.any")
  public init(generation: UInt64, parties: UInt64, arrived: UInt64, queued: Int) {
    self.generation = generation
    self.parties = parties
    self.arrived = arrived
    self.queued = queued
  }
}

/// Fixed-storage reusable barrier for a fixed machine party count.
///
/// A barrier generation completes exactly when `parties` arrivals have been
/// committed. The first `parties - 1` arrivals of a generation
/// occupy intrusive FIFO waiter slots; the final arrival does not queue. It
/// atomically resets the count for the next generation, advances the
/// generation word and publishes release evidence for every queued participant
/// in arrival order. Fast participants may then enter the next generation
/// even before every released thread has been scheduled again; exact ticket
/// serials keep a late timeout or cancellation addressed to the old
/// generation from consuming a later use of the same fixed slot.
///
/// Cancellation retracts an arrival only when that arrival is still queued.
/// Retraction decrements the generation's committed count, so a participant
/// whose timeout wins no longer contributes to the barrier. If cancellation
/// fails for a ticket the scheduler knows was live, generation completion had
/// already won and the scheduler-boundary adapter reports release. This is
/// the same grant-before-timeout linearization as the sleeping locks, while
/// preserving exact accounting for a cancellation that genuinely wins.
///
/// A barrier has no owner and therefore no priority-inheritance edge. The
/// missing participants are a set rather than one executable owner, and the
/// completing thread is not an owner of the waiters it releases. Machines
/// that need a rendezvous with donation must represent that dependency in
/// scheduler policy outside this primitive rather than inventing one owner.
///
/// All state and waiter storage is caller-pinned. The primitive allocates
/// nothing and never performs a scheduler transition itself. Interrupt-safe
/// forms mask exactly the outer barrier gate; because the embedded wait queue
/// is private to the barrier, that one outer mask covers count mutation,
/// admission, generation completion, wake transfer and cancellation as one
/// serialized edge.
///
/// The caller's bounded architecture `pause` shapes only contention on that
/// short outer gate. It never represents rendezvous waiting, which is exact
/// FIFO admission followed by scheduler parking, never runs on an uncontended
/// gate fast path and cannot change generation or FIFO order because every
/// mutation still occurs only inside the gate. Interrupt forms run any lost
/// gate retry inside the caller's mask, so the closure remains bounded,
/// non-sleeping, non-faulting and non-allocating fixed work.
public struct KernelBarrier: ~Copyable {
  private let gate = KernelSpinLock(class: .barrierState)
  private let state: AdvancedPinnedCell<KernelBarrierState>
  private let queue: KernelWaitQueue

  /// Create a reusable barrier over caller-pinned state by adopting one empty
  /// fixed-storage wait queue. Consumption is part of the contract: after
  /// adoption the queue is private to the barrier and cannot be used as an
  /// independently serialized object. `parties` must be nonzero.
  ///
  /// The queue must have capacity for `parties - 1` simultaneous waiters.
  /// That shape makes admission storage exact rather than a secondary dynamic
  /// limit: whenever fewer than `parties - 1` arrivals are committed, a slot
  /// must exist, and when `parties - 1` are committed the next arrival is the
  /// final one and needs no slot. An undersized queue is rejected here because
  /// it could never complete the rendezvous.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the state storage is initialized, pinned and reached only through this
  // value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<KernelBarrierState>,
    queue: consuming KernelWaitQueue,
    parties: UInt64
  ) {
    guard parties != 0, UInt64(queue.capacity()) >= parties - 1 else { return nil }
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = KernelBarrierState()
    state.pointee.parties = parties
    self.state = state
    self.queue = consume queue
  }

  // Caller holds the outer gate. Because the queue is private, no operation
  // can take its embedded gate before the outer gate in the opposite order.
  @_semantics("tarwin.context.any")
  private borrowing func arriveCritical(
    thread: UInt64,
    context: UInt64,
    release: (WaitWake) -> Void
  ) -> BarrierArriveResult {
    guard thread != 0 else { return .invalid }
    let completedGeneration = state.pointee.generation
    let nextCount = state.pointee.arrived + 1
    if nextCount == state.pointee.parties {
      state.pointee.arrived = 0
      state.pointee.generation &+= 1
      let releases = queue.wake(count: .max, ready: release)
      return .completed(generation: completedGeneration, releases: releases)
    }

    guard let ticket = queue.prepare(thread: thread, context: context) else {
      return .full
    }
    state.pointee.arrived = nextCount
    return .queued(BarrierTicket(ticket))
  }

  /// Commit one arrival. The operation itself never sleeps: `.queued` is the
  /// exact ticket a scheduler parks, while `.completed` means this caller
  /// released the generation and continues immediately.
  ///
  /// `release` receives frozen FIFO evidence for every already queued
  /// participant when this is the final arrival. As with the underlying wait
  /// queue, it runs inside synchronization gates and must be bounded,
  /// non-sleeping, non-faulting and non-allocating fixed work.
  @_semantics("tarwin.context.any")
  public borrowing func arrive(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    release: (WaitWake) -> Void = { _ in }
  ) -> BarrierArriveResult {
    gate.lock(pause: pause)
    let result = arriveCritical(thread: thread, context: context, release: release)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `arrive`. The architecture mask covers admission,
  /// generation completion, reset and the complete FIFO release batch as one
  /// edge. The scheduler transition represented by each release remains
  /// outside this primitive even though its evidence is published here.
  @_semantics("tarwin.context.any")
  public borrowing func arriveInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> BarrierArriveResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = arriveCritical(thread: thread, context: context, release: release)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelCritical(_ ticket: BarrierTicket) -> Bool {
    guard queue.cancel(ticket.wait) else { return false }
    state.pointee.arrived -= 1
    return true
  }

  /// Retract one still-queued arrival. True means timeout or cancellation won
  /// before generation completion and the arrival no longer counts. False
  /// means the ticket is stale or the generation's completion edge had
  /// already won; for a ticket known to be live, the blocking adapter treats
  /// false as release rather than timeout.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: BarrierTicket
  ) -> Bool {
    gate.lock(pause: pause)
    let removed = cancelCritical(ticket)
    gate.unlock()
    return removed
  }

  /// Interrupt-safe form of `cancel`. Ticket generation validation, count
  /// retraction and queue-list surgery occur in the same masked edge.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: BarrierTicket,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> Bool {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let removed = cancelCritical(ticket)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return removed
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func snapshotCritical() -> KernelBarrierSnapshot {
    KernelBarrierSnapshot(
      generation: state.pointee.generation,
      parties: state.pointee.parties,
      arrived: state.pointee.arrived,
      queued: queue.queuedCount())
  }

  /// Exact constant-time diagnostic state. The snapshot is serialized with
  /// admission, completion and cancellation rather than assembled from racy
  /// counter samples.
  @_semantics("tarwin.context.any")
  public borrowing func snapshot() -> KernelBarrierSnapshot {
    gate.lock()
    let snapshot = snapshotCritical()
    gate.unlock()
    return snapshot
  }

  /// Interrupt-safe form of `snapshot`.
  @_semantics("tarwin.context.any")
  public borrowing func snapshotInterrupts(
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBarrierSnapshot {
    let ticket = gate.lockInterrupts(mask: mask)
    let snapshot = snapshotCritical()
    gate.unlockInterrupts(ticket, restore: restore)
    return snapshot
  }
}
