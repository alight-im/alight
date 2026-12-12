import Synchronization

/// One scheduler-owned waiter slot. Generation prevents a stale timeout or
/// cancellation from removing a later use of the same slot.
public struct WaitQueueSleeper {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var queued = false
  fileprivate var next = -1
  fileprivate var previous = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct WaitTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public enum WaitPrepareResult: Equatable {
  case queued(WaitTicket)
  case excluded
  case full
  case invalid
}

public struct WaitWake: Equatable, Sendable {
  public let ticket: WaitTicket
  public let thread: UInt64
  public let context: UInt64
}

/// FIFO blocking for a condition. The queue only changes a waiter from queued
/// to ready; the scheduler performs the actual state transition after return.
///
/// The gate is a plain spinlock held for constant work in every operation.
/// A composition whose admission, cancellation, wake or evidence read can run
/// both in interrupt context and below it uses the `Interrupts` forms:
/// masking only around the outer call is easy to miss, and entering the gate
/// unmasked lets an interrupt on the same CPU spin on a lock its interrupted
/// victim already holds.
///
/// The caller's bounded architecture `pause` shapes only contention on that
/// short queue gate. It never represents condition waiting, which is exact
/// FIFO admission followed by scheduler parking, never runs on an uncontended
/// gate fast path and cannot change FIFO order because every mutation still
/// occurs only inside the gate. Interrupt forms run any lost gate retry
/// inside the caller's mask. Diagnostic cardinality reads do not expose the
/// hint.
public struct KernelWaitQueue: ~Copyable {
  private let gate = KernelSpinLock(class: .waitQueueState)
  private let sleepers: PinnedSlab<WaitQueueSleeper>
  private let head: PinnedCell<Int>
  private let tail: PinnedCell<Int>
  // Free slots are threaded through `next`, so prepare never scans the sleeper
  // array. The queued list is doubly linked, which makes timeout cancellation
  // slot surgery rather than another scan.
  private let freeHead = Atomic<Int>(-1)
  // The FIFO chain's cardinality is metadata rather than a derived scan.
  // It changes only while `gate` is held; atomic storage makes the value
  // readable from this noncopyable queue's nonmutating public operation.
  private let queuedTotal = Atomic<Int>(0)

  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>,
    head: UnsafeMutablePointer<Int>,
    tail: UnsafeMutablePointer<Int>
  ) {
    guard let sleepers = unsafe PinnedSlab(sleepers) else { return nil }
    let head = unsafe PinnedCell(head)
    let tail = unsafe PinnedCell(tail)
    head.pointee = -1
    tail.pointee = -1
    for i in sleepers.indices {
      sleepers[i].thread = 0
      sleepers[i].context = 0
      sleepers[i].serial = 0
      sleepers[i].queued = false
      sleepers[i].next = i + 1 == sleepers.count ? -1 : i + 1
      sleepers[i].previous = -1
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    freeHead.store(0, ordering: .relaxed)
  }

  @_semantics("tarwin.context.any")
  private func prepareLocked(thread: UInt64, context: UInt64) -> WaitTicket? {
    let i = freeHead.load(ordering: .relaxed)
    guard i != -1 else { return nil }
    guard sleepers[i].serial != .max else { return nil }
    sleepers[i].serial += 1
    freeHead.store(sleepers[i].next, ordering: .relaxed)
    sleepers[i].thread = thread
    sleepers[i].context = context
    sleepers[i].queued = true
    sleepers[i].next = -1
    if tail.pointee == -1 {
      sleepers[i].previous = -1
      head.pointee = i
    } else {
      sleepers[i].previous = tail.pointee
      sleepers[tail.pointee].next = i
    }
    tail.pointee = i
    queuedTotal.store(queuedTotal.load(ordering: .relaxed) + 1, ordering: .relaxed)
    return WaitTicket(slot: i, serial: sleepers[i].serial)
  }

  @_semantics("tarwin.context.any")
  public borrowing func prepare(
    pause: () -> Void = {}, thread: UInt64, context: UInt64
  ) -> WaitTicket? {
    guard thread != 0 else { return nil }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return prepareLocked(thread: thread, context: context)
  }

  /// Interrupt-safe admission. `mask` runs before the gate is taken and the
  /// matching `restore` runs immediately after it is released; the queueing
  /// itself is exactly `prepare`'s constant-time intrusive insertion. Use it
  /// where an interrupt context on the same CPU can admit, cancel, wake or
  /// inspect this queue.
  @_semantics("tarwin.context.any")
  public borrowing func prepareInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> WaitTicket? {
    guard thread != 0 else { return nil }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let prepared = prepareLocked(thread: thread, context: context)
    gate.unlockInterrupts(ticket, restore: restore)
    return prepared
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func prepareUnlessLocked(
    thread: UInt64, context: UInt64, exclude: () -> Bool
  ) -> WaitPrepareResult {
    if exclude() { return .excluded }
    guard let ticket = prepareLocked(thread: thread, context: context) else { return .full }
    return .queued(ticket)
  }

  /// Queue exactly as `prepare`, but evaluate `exclude` while holding the
  /// queue lock. A completion-style producer that stores its predicate before
  /// waking the queue therefore cannot both wake this waiter and make the
  /// caller believe no waiter was queued.
  @_semantics("tarwin.context.any")
  public borrowing func prepareUnless(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, exclude: () -> Bool
  ) -> WaitPrepareResult {
    guard thread != 0 else { return .invalid }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return prepareUnlessLocked(thread: thread, context: context, exclude: exclude)
  }

  /// Interrupt-safe excluded admission. The exclusion predicate keeps its
  /// exact position inside the queue lock, now inside the masked section, so
  /// the predicate edge and the insertion stay one atomic edge exactly as
  /// `prepareUnless` has it.
  @_semantics("tarwin.context.any")
  public borrowing func prepareUnlessInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, exclude: () -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> WaitPrepareResult {
    guard thread != 0 else { return .invalid }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = prepareUnlessLocked(thread: thread, context: context, exclude: exclude)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Remove a queued slot directly. Callers validate the ticket generation
  /// (or take the live head) before calling, so following `previous`/`next` is
  /// exact list surgery and cannot unlink a stale slot.
  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) -> (thread: UInt64, context: UInt64, serial: UInt64)? {
    guard sleepers.indices.contains(slot), sleepers[slot].queued else { return nil }
    let previous = sleepers[slot].previous
    let next = sleepers[slot].next
    if previous == -1 { head.pointee = next } else { sleepers[previous].next = next }
    if next == -1 { tail.pointee = previous } else { sleepers[next].previous = previous }
    let found = (sleepers[slot].thread, sleepers[slot].context, sleepers[slot].serial)
    queuedTotal.store(queuedTotal.load(ordering: .relaxed) - 1, ordering: .relaxed)
    sleepers[slot].thread = 0
    sleepers[slot].context = 0
    sleepers[slot].queued = false
    sleepers[slot].previous = -1
    if sleepers[slot].serial == .max {
      sleepers[slot].next = -1
    } else {
      sleepers[slot].next = freeHead.load(ordering: .relaxed)
      freeHead.store(slot, ordering: .relaxed)
    }
    return found
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelLocked(_ ticket: WaitTicket) -> Bool {
    guard sleepers[ticket.slot].queued, sleepers[ticket.slot].serial == ticket.serial else {
      return false
    }
    return unlink(ticket.slot) != nil
  }

  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: WaitTicket
  ) -> Bool {
    guard sleepers.indices.contains(ticket.slot) else { return false }
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return cancelLocked(ticket)
  }

  /// Interrupt-safe cancellation. Generation validation and the exact list
  /// surgery are `cancel`'s own, inside the masked section.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: WaitTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    guard sleepers.indices.contains(ticket.slot) else { return false }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let cancelled = cancelLocked(ticket)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return cancelled
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func wakeLocked(count: UInt32, ready: (WaitWake) -> Void) -> UInt32 {
    var woken: UInt32 = 0
    while woken < count, head.pointee != -1 {
      let slot = head.pointee
      let serial = sleepers[slot].serial
      guard let item = unlink(slot) else { break }
      woken += 1
      ready(WaitWake(
        ticket: WaitTicket(slot: slot, serial: serial), thread: item.thread, context: item.context))
    }
    return woken
  }

  /// Wake at most `count` waiters in FIFO order. `count` zero wakes nobody;
  /// use `UInt32.max` for wake-all.
  @_semantics("tarwin.context.any")
  public borrowing func wake(
    pause: () -> Void = {}, count: UInt32, ready: (WaitWake) -> Void
  ) -> UInt32 {
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return wakeLocked(count: count, ready: ready)
  }

  /// Interrupt-safe wake. The mask covers the whole FIFO drain exactly as the
  /// gate did, so each `ready` publication keeps its position inside the
  /// atomic queue mutation: an interrupt-driven producer cannot observe or
  /// publish a half-updated chain, and the exact interrupt state returns only
  /// after every woken waiter's evidence is published.
  @_semantics("tarwin.context.any")
  public borrowing func wakeInterrupts(
    pause: () -> Void = {},
    count: UInt32, ready: (WaitWake) -> Void,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> UInt32 {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let woken = wakeLocked(count: count, ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return woken
  }

  /// Immutable number of fixed waiter slots supplied at initialization. The
  /// count is exact storage shape, not a snapshot of occupancy, so reading it
  /// needs no gate.
  @_semantics("tarwin.context.any")
  public borrowing func capacity() -> Int {
    sleepers.count
  }

  @_semantics("tarwin.context.any")
  public borrowing func queuedCount() -> Int {
    gate.lock()
    defer { gate.unlock() }
    return queuedTotal.load(ordering: .relaxed)
  }

  /// Interrupt-safe queued-cardinality read. The counter is gate-protected
  /// metadata, so the read takes the gate under the same mask discipline as
  /// every other operation rather than racing an interrupted mutation.
  @_semantics("tarwin.context.any")
  public borrowing func queuedCountInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Int {
    let ticket = gate.lockInterrupts(mask: mask)
    let count = queuedTotal.load(ordering: .relaxed)
    gate.unlockInterrupts(ticket, restore: restore)
    return count
  }
}

public struct CompletionTicket: Equatable, Sendable {
  public let ticket: WaitTicket
}

public enum CompletionWaitResult: Equatable {
  case alreadyComplete
  case queued(CompletionTicket)
  case full
  case invalid
}

/// Exactly-once evidence for permanent completion publication.
/// `.completed` means this call performed the false-to-done publication edge
/// and itself drained the waiters present at that edge; `grants` is the exact
/// FIFO release count. `.alreadyComplete` means completion had already been
/// published, so this call changed no state and forwarded no waiters. A racer
/// that loses while the winner is still draining still receives
/// `.alreadyComplete`: the permanent publication edge, not drain completion,
/// is the ownership boundary, and the winner forwards the complete batch.
public enum CompletionPublication: Equatable, Sendable {
  case completed(grants: UInt32)
  case alreadyComplete
}

/// Single-completion blocking. Completion is permanent and wakes every waiter;
/// later waiters complete immediately.
///
/// The caller's bounded architecture `pause` shapes only contention on the
/// embedded queue gate during admission, completion drain or cancellation. It
/// never represents completion waiting, which is scheduler parking after exact
/// FIFO admission, and never runs on an uncontended gate fast path.
public struct KernelCompletion: ~Copyable {
  private let done = Atomic<Bool>(false)
  private let queue: KernelWaitQueue

  @_semantics("tarwin.context.any")
  public init(queue: consuming KernelWaitQueue) {
    self.queue = consume queue
  }

  @_semantics("tarwin.context.any")
  public borrowing func wait(
    pause: () -> Void = {}, thread: UInt64, context: UInt64
  ) -> CompletionWaitResult {
    switch queue.prepareUnless(pause: pause, thread: thread, context: context, exclude: {
      done.load(ordering: .acquiring)
    }) {
    case .queued(let ticket): return .queued(CompletionTicket(ticket: ticket))
    case .excluded: return .alreadyComplete
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe wait admission. The completion predicate keeps its exact
  /// position inside the queue gate, now inside the masked section, so an
  /// interrupt-driven completion cannot both wake this waiter and make the
  /// caller believe no waiter was queued.
  @_semantics("tarwin.context.any")
  public borrowing func waitInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> CompletionWaitResult {
    switch queue.prepareUnlessInterrupts(
      pause: pause, thread: thread, context: context,
      exclude: { done.load(ordering: .acquiring) },
      mask: mask, restore: restore
    ) {
    case .queued(let ticket): return .queued(CompletionTicket(ticket: ticket))
    case .excluded: return .alreadyComplete
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete permanently and drain the committed FIFO batch exactly once.
  /// Repeating completion is harmless but performs no second queue drain:
  /// permanent publication has already excluded every later waiter, while the
  /// first publisher owns every waiter committed before that edge. The repeat
  /// therefore returns zero. This keeps the legacy count-only operation from
  /// stealing the release batch of an exactly-once publisher racing it.
  @_semantics("tarwin.context.any")
  public borrowing func complete(
    pause: () -> Void = {}, ready: (WaitWake) -> Void
  ) -> UInt32 {
    guard done.compareExchange(
      expected: false, desired: true, ordering: .acquiringAndReleasing
    ).exchanged else { return 0 }
    return queue.wake(pause: pause, count: .max, ready: ready)
  }

  /// Complete permanently exactly once and report whether this call performed
  /// the publication edge. The winning compare-exchange publishes every write
  /// that preceded it before any waiter release is forwarded; the same edge is
  /// acquiring on loss, so `.alreadyComplete` is safe completion evidence for
  /// state published before the winner's edge. Only that winner drains the
  /// queue. A losing call performs no second drain because all
  /// admissions after the publication edge complete immediately and every
  /// already committed waiter belongs to the winner's exact FIFO batch.
  @_semantics("tarwin.context.any")
  public borrowing func completeOnce(
    pause: () -> Void = {}, ready: (WaitWake) -> Void
  ) -> CompletionPublication {
    guard done.compareExchange(
      expected: false, desired: true, ordering: .acquiringAndReleasing
    ).exchanged else { return .alreadyComplete }
    return .completed(grants: queue.wake(pause: pause, count: .max, ready: ready))
  }

  /// Interrupt-safe completion. The permanent done word is published before
  /// the masked drain exactly as `complete` publishes it before the gate, so
  /// a later admission on any CPU completes immediately while the woken
  /// waiters keep their FIFO order inside the masked section.
  @_semantics("tarwin.context.any")
  public borrowing func completeInterrupts(
    pause: () -> Void = {},
    ready: (WaitWake) -> Void,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> UInt32 {
    guard done.compareExchange(
      expected: false, desired: true, ordering: .acquiringAndReleasing
    ).exchanged else { return 0 }
    return queue.wakeInterrupts(
      pause: pause, count: .max, ready: ready, mask: mask, restore: restore)
  }

  /// Interrupt-safe exactly-once completion. As in `completeInterrupts`, the
  /// permanent atomic publication precedes the masked FIFO drain. The winner
  /// alone enters that drain; a losing caller performs no mask pair because it
  /// has no queue mutation or wake publication to serialize.
  @_semantics("tarwin.context.any")
  public borrowing func completeOnceInterrupts(
    pause: () -> Void = {},
    ready: (WaitWake) -> Void,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> CompletionPublication {
    guard done.compareExchange(
      expected: false, desired: true, ordering: .acquiringAndReleasing
    ).exchanged else { return .alreadyComplete }
    return .completed(
      grants: queue.wakeInterrupts(
        pause: pause, count: .max, ready: ready, mask: mask, restore: restore))
  }

  @_semantics("tarwin.context.any")
  public borrowing func isComplete() -> Bool {
    done.load(ordering: .acquiring)
  }

  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: CompletionTicket
  ) -> Bool {
    queue.cancel(pause: pause, ticket.ticket)
  }

  /// Interrupt-safe cancellation of one completion wait.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: CompletionTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    queue.cancelInterrupts(pause: pause, ticket.ticket, mask: mask, restore: restore)
  }
}
