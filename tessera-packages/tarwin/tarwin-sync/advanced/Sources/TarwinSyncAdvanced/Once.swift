import TarwinSync

private enum OncePhase: UInt8 {
  case idle = 0
  case running = 1
  case complete = 2
}

private enum OnceGrant: UInt8 {
  case none = 0
  case complete = 1
  case execute = 2
}

/// One scheduler-owned waiter slot of a `KernelOnce`. Slots are fixed storage:
/// a granted slot remains occupied until the owner or its losing timer observes
/// the grant, because reuse before that edge could erase whether the waiter
/// inherited execution or merely observed completion.
public struct OnceWaiter {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var precedence: UInt32 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var queued = false
  fileprivate var grant = OnceGrant.none.rawValue
  fileprivate var next = -1
  fileprivate var previous = -1
  /// Position of this waiter in the intrusive maximum-precedence heap.
  fileprivate var heapIndex = -1
  /// The waiter slot at the heap position numbered by this entry's own index.
  /// The waiter array therefore carries both nodes and heap storage without an
  /// allocation or a second fixed array at the composition boundary.
  fileprivate var heapSlot = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Queue and execution state pinned beside a `KernelOnce` by its caller.
public struct OnceQueueState {
  fileprivate var head = -1
  fileprivate var tail = -1
  fileprivate var freeHead = -1
  fileprivate var heapCount = 0
  fileprivate var queuedTotal = 0
  fileprivate var phase = OncePhase.idle.rawValue
  fileprivate var executor: UInt64 = 0
  fileprivate var executorBaseContext: UInt64 = 0
  fileprivate var executorBasePrecedence: UInt32 = 0
  fileprivate var inheritedContext: UInt64 = 0
  fileprivate var inheritedPrecedence: UInt32 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One wait on one `KernelOnce`. The ticket names both the fixed slot use and
/// the waiting scheduler thread; it is not evidence of a grant by itself.
public struct OnceTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
  fileprivate let thread: UInt64
}

/// A donation edge created when a queued initializer waiter has higher
/// precedence than the executor's current inherited state.
public struct OnceDonation: Equatable, Sendable {
  public let executor: UInt64
  public let context: UInt64
  public let precedence: UInt32
}

/// Snapshot of the current initializer executor's base and inherited
/// scheduling state. Cancellation publication uses the state at the exact
/// queue-gate mutation rather than a later racy sample.
public struct OnceOwnerState: Equatable, Sendable {
  public let thread: UInt64
  public let context: UInt64
  public let basePrecedence: UInt32
  public let inheritedContext: UInt64
  public let inheritedPrecedence: UInt32

  @_semantics("tarwin.context.any")
  public init(
    thread: UInt64, context: UInt64, basePrecedence: UInt32,
    inheritedContext: UInt64, inheritedPrecedence: UInt32
  ) {
    self.thread = thread
    self.context = context
    self.basePrecedence = basePrecedence
    self.inheritedContext = inheritedContext
    self.inheritedPrecedence = inheritedPrecedence
  }
}

public enum OnceBeginResult: Equatable {
  /// The caller is the executor and must eventually finish or abandon the
  /// initialization attempt. No initialization closure has run inside the
  /// primitive.
  case execute
  /// Initialization is already complete.
  case complete
  /// The caller is queued behind the current executor. Donation evidence is
  /// present exactly when this admission raised the executor's inheritance.
  case queued(OnceTicket, donation: OnceDonation?)
  case full
  case invalid
}

/// Nonblocking once admission evidence. This form never manufactures a
/// waiter: `.execute` means the caller became executor exactly as
/// `OnceBeginResult.execute` does, `.complete` means permanent completion
/// was already visible, `.running` means another executor owned the attempt
/// at the admission edge, and `.invalid` is the same identity or reentrant
/// executor refusal as blocking admission. No timeout, cancellation or
/// fixed-storage case exists because no ticket is admitted.
public enum OnceTryBeginResult: Equatable {
  case execute
  case complete
  case running
  case invalid
}

public enum OnceWakeKind: UInt8, Equatable, Sendable {
  /// Initialization completed; the woken waiter has no executor duty.
  case complete
  /// The prior executor abandoned a retryable attempt and execution was
  /// handed to this waiter in FIFO order.
  case execute
}

/// Frozen wake evidence for one `KernelOnce` waiter.
public struct OnceWake: Equatable, Sendable {
  public let ticket: OnceTicket
  public let thread: UInt64
  public let context: UInt64
  public let kind: OnceWakeKind
  /// Scheduling state inherited by a newly handed-off executor. It is zero
  /// for completion wakes, which do not transfer execution.
  public let inheritedContext: UInt64
  public let inheritedPrecedence: UInt32

  @_semantics("tarwin.context.any")
  public init(
    ticket: OnceTicket, thread: UInt64, context: UInt64, kind: OnceWakeKind,
    inheritedContext: UInt64 = 0, inheritedPrecedence: UInt32 = 0
  ) {
    self.ticket = ticket
    self.thread = thread
    self.context = context
    self.kind = kind
    self.inheritedContext = inheritedContext
    self.inheritedPrecedence = inheritedPrecedence
  }
}

public enum OnceFinishResult: Equatable {
  /// Completion became permanent and this many queued waiters were granted
  /// completion evidence in FIFO order.
  case completed(woken: UInt32)
  case invalid
}

public enum OnceAbandonResult: Equatable {
  /// No waiter existed; the once is unexecuted and a later begin starts a new
  /// attempt.
  case idle
  /// The oldest waiter became the executor. Its wake evidence is exact and
  /// already frozen; later begin calls cannot overtake it.
  case handedOff(OnceWake)
  case invalid
}

public enum OnceCancelResult: Equatable {
  /// Timeout or cancellation removed a still-queued waiter.
  case cancelled
  /// Completion had already won for this ticket; the grant was consumed.
  case complete
  /// Execution handoff had already won for this ticket; the grant was
  /// consumed and the caller now owns the initialization attempt.
  case execute
  /// The ticket names no live wait or unconsumed grant of this once.
  case stale
  case invalid
}

public enum OnceConsumeResult: Equatable {
  case complete
  case execute
  /// The ticket is still queued or was cancelled before any grant.
  case notGranted
  case stale
  case invalid
}

/// Exactly-once initialization arbitration with FIFO waiting, retryable
/// execution handoff and priority inheritance.
///
/// `KernelOnce` is a synchronization primitive, not an initialization runtime:
/// it never invokes the caller's initialization closure. The caller selected by
/// `.execute` performs initialization outside the primitive and then either
/// publishes success with `finish` or abandons a retryable attempt with
/// `abandon`. Completion is permanent. Abandonment is not failure oblivion: it
/// is valid only when the caller has rolled back or never committed the
/// initialization edge, because the oldest waiter becomes the next executor.
///
/// Waiting is fixed-capacity and FIFO. A waiter whose precedence exceeds the
/// executor's inherited precedence publishes exact donation evidence. Execution
/// handoff transfers executor duty inside the queue gate before scheduler wake
/// publication, so no later `begin` can overtake the handed-off executor.
///
/// A grant has two edges just as an edge wait does: removal from the queue by
/// completion or abandonment, then owner-side observation through
/// `consumeGrant` or a losing `cancel`. The slot is not reusable between those
/// edges. This makes a timeout that resumes before the owner unambiguous: if
/// cancellation removes the queued ticket it won; if it observes `.complete`
/// or `.execute`, the grant had already won and the waiter must act on it.
///
/// All storage is caller-pinned. The primitive allocates nothing and performs
/// no blocking transition itself. Interrupt-safe forms mask exactly the queue
/// gate; the scheduler park remains outside the architecture mask.
///
/// Waiting on initialization is represented by fixed tickets and scheduler
/// parking, not by spinning inside this primitive. The optional `pause` on
/// state-moving operations is narrower: it is the caller's bounded
/// architecture relaxation hint for contention on the short internal queue
/// gate. It never runs on an uncontended gate fast path, never shapes the
/// sleeping initialization wait and never changes FIFO admission or handoff.
/// In interrupt forms it runs inside the caller's mask and must be
/// non-sleeping, non-faulting, non-allocating fixed work.
public struct KernelOnce: ~Copyable {
  private let gate = KernelSpinLock(class: .onceState)
  private let waiters: AdvancedPinnedSlab<OnceWaiter>
  private let queue: AdvancedPinnedCell<OnceQueueState>

  // Invariant: The caller promises the storage is initialized, pinned and
  // reached only through this value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    waiters: UnsafeMutableBufferPointer<OnceWaiter>,
    state: UnsafeMutablePointer<OnceQueueState>
  ) {
    guard let waiters = unsafe AdvancedPinnedSlab(waiters) else { return nil }
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = OnceQueueState()
    state.pointee.freeHead = 0
    for i in waiters.indices {
      waiters[i] = OnceWaiter()
      waiters[i].next = i + 1 == waiters.count ? -1 : i + 1
    }
    self.waiters = waiters
    self.queue = state
  }

  @_semantics("tarwin.context.any")
  private func takeFreeSlot() -> Int? {
    let slot = queue.pointee.freeHead
    guard slot != -1 else { return nil }
    queue.pointee.freeHead = waiters[slot].next
    waiters[slot].next = -1
    return slot
  }

  @_semantics("tarwin.context.any")
  private func retireSlot(_ slot: Int) {
    let serial = waiters[slot].serial
    // This entry may simultaneously carry heap-array position `slot`; that
    // storage belongs to the queue, not to the waiter being retired.
    let heapStorage = waiters[slot].heapSlot
    waiters[slot] = OnceWaiter()
    waiters[slot].serial = serial
    waiters[slot].heapSlot = heapStorage
    guard serial != .max else { return }
    waiters[slot].next = queue.pointee.freeHead
    queue.pointee.freeHead = slot
  }

  @_semantics("tarwin.context.any")
  private func append(_ slot: Int) {
    let previous = queue.pointee.tail
    waiters[slot].previous = previous
    waiters[slot].next = -1
    if previous == -1 { queue.pointee.head = slot } else { waiters[previous].next = slot }
    queue.pointee.tail = slot
    queue.pointee.queuedTotal += 1
  }

  @_semantics("tarwin.context.any")
  private func heapHigher(_ first: Int, _ second: Int) -> Bool {
    waiters[first].precedence > waiters[second].precedence
  }

  @_semantics("tarwin.context.any")
  private func heapSwap(_ first: Int, _ second: Int) {
    let firstSlot = waiters[first].heapSlot
    let secondSlot = waiters[second].heapSlot
    waiters[first].heapSlot = secondSlot
    waiters[second].heapSlot = firstSlot
    waiters[firstSlot].heapIndex = second
    waiters[secondSlot].heapIndex = first
  }

  @_semantics("tarwin.context.any")
  private func heapSiftUp(_ position: Int) {
    var child = position
    while child > 0 {
      let parent = (child - 1) / 2
      guard heapHigher(waiters[child].heapSlot, waiters[parent].heapSlot) else { return }
      heapSwap(child, parent)
      child = parent
    }
  }

  @_semantics("tarwin.context.any")
  private func heapSiftDown(_ position: Int) {
    var parent = position
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      guard left < queue.pointee.heapCount else { return }
      var largest = parent
      if heapHigher(waiters[left].heapSlot, waiters[largest].heapSlot) { largest = left }
      if right < queue.pointee.heapCount,
        heapHigher(waiters[right].heapSlot, waiters[largest].heapSlot)
      {
        largest = right
      }
      guard largest != parent else { return }
      heapSwap(parent, largest)
      parent = largest
    }
  }

  @_semantics("tarwin.context.any")
  private func heapInsert(_ slot: Int) {
    let position = queue.pointee.heapCount
    queue.pointee.heapCount += 1
    waiters[position].heapSlot = slot
    waiters[slot].heapIndex = position
    heapSiftUp(position)
  }

  @_semantics("tarwin.context.any")
  private func heapRemove(_ slot: Int) {
    let position = waiters[slot].heapIndex
    guard position != -1 else { return }
    let lastPosition = queue.pointee.heapCount - 1
    let lastSlot = waiters[lastPosition].heapSlot
    queue.pointee.heapCount -= 1
    waiters[lastPosition].heapSlot = -1
    if position != lastPosition {
      waiters[position].heapSlot = lastSlot
      waiters[lastSlot].heapIndex = position
      if position > 0,
        heapHigher(lastSlot, waiters[(position - 1) / 2].heapSlot)
      {
        heapSiftUp(position)
      } else {
        heapSiftDown(position)
      }
    }
    waiters[slot].heapIndex = -1
  }

  /// Detach one queued waiter from the FIFO and inheritance heap without
  /// retiring its slot. Grant and cancellation differ in that second edge:
  /// cancellation retires immediately, while a grant remains occupied until
  /// its owner or a losing cancellation observes it.
  @_semantics("tarwin.context.any")
  private func detach(_ slot: Int) -> (
    thread: UInt64, context: UInt64, precedence: UInt32, serial: UInt64
  )? {
    guard waiters.indices.contains(slot), waiters[slot].queued else { return nil }
    let previous = waiters[slot].previous
    let next = waiters[slot].next
    if previous == -1 { queue.pointee.head = next } else { waiters[previous].next = next }
    if next == -1 { queue.pointee.tail = previous } else { waiters[next].previous = previous }
    heapRemove(slot)
    let found = (
      waiters[slot].thread, waiters[slot].context, waiters[slot].precedence,
      waiters[slot].serial
    )
    queue.pointee.queuedTotal -= 1
    waiters[slot].queued = false
    waiters[slot].previous = -1
    waiters[slot].next = -1
    return found
  }

  @_semantics("tarwin.context.any")
  private func recomputeInheritedLocked() {
    var precedence = queue.pointee.executorBasePrecedence
    var context = queue.pointee.executorBaseContext
    if queue.pointee.heapCount != 0 {
      let highest = waiters[0].heapSlot
      if waiters[highest].precedence > precedence {
        precedence = waiters[highest].precedence
        context = waiters[highest].context
      }
    }
    queue.pointee.inheritedPrecedence = precedence
    queue.pointee.inheritedContext = context
  }

  @_semantics("tarwin.context.any")
  private func ownerStateLocked() -> OnceOwnerState {
    OnceOwnerState(
      thread: queue.pointee.executor,
      context: queue.pointee.executorBaseContext,
      basePrecedence: queue.pointee.executorBasePrecedence,
      inheritedContext: queue.pointee.inheritedContext,
      inheritedPrecedence: queue.pointee.inheritedPrecedence)
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func claimExecutorLocked(
    thread: UInt64, context: UInt64, precedence: UInt32
  ) {
    queue.pointee.phase = OncePhase.running.rawValue
    queue.pointee.executor = thread
    queue.pointee.executorBaseContext = context
    queue.pointee.executorBasePrecedence = precedence
    queue.pointee.inheritedContext = context
    queue.pointee.inheritedPrecedence = precedence
  }

  @_semantics("tarwin.context.any")
  private borrowing func beginLocked(
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> OnceBeginResult {
    if queue.pointee.phase == OncePhase.complete.rawValue { return .complete }
    if queue.pointee.phase == OncePhase.idle.rawValue {
      claimExecutorLocked(thread: thread, context: context, precedence: precedence)
      return .execute
    }
    guard queue.pointee.executor != thread else { return .invalid }
    guard let slot = takeFreeSlot(), waiters[slot].serial != .max else { return .full }
    waiters[slot].serial += 1
    waiters[slot].thread = thread
    waiters[slot].context = context
    waiters[slot].precedence = precedence
    waiters[slot].queued = true
    waiters[slot].grant = OnceGrant.none.rawValue
    append(slot)
    heapInsert(slot)

    var donation: OnceDonation?
    if precedence > queue.pointee.inheritedPrecedence {
      queue.pointee.inheritedPrecedence = precedence
      queue.pointee.inheritedContext = context
      donation = OnceDonation(
        executor: queue.pointee.executor, context: context, precedence: precedence)
    }
    return .queued(
      OnceTicket(slot: slot, serial: waiters[slot].serial, thread: thread),
      donation: donation)
  }

  /// Begin or join initialization. `thread` and `context` are nonzero
  /// scheduler identifiers and evidence; `precedence` participates in
  /// inheritance while the thread is queued. A running executor re-entering
  /// its own once is invalid because it could never complete while waiting
  /// for itself.
  @_semantics("tarwin.context.any")
  public borrowing func begin(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> OnceBeginResult {
    guard thread != 0, context != 0 else { return .invalid }
    gate.lock(pause: pause)
    let result = beginLocked(thread: thread, context: context, precedence: precedence)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `begin`; only the queue gate is inside the mask.
  @_semantics("tarwin.context.any")
  public borrowing func beginInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> OnceBeginResult {
    guard thread != 0, context != 0 else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = beginLocked(thread: thread, context: context, precedence: precedence)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func tryBeginLocked(
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> OnceTryBeginResult {
    if queue.pointee.phase == OncePhase.complete.rawValue { return .complete }
    if queue.pointee.phase == OncePhase.idle.rawValue {
      claimExecutorLocked(thread: thread, context: context, precedence: precedence)
      return .execute
    }
    guard queue.pointee.executor != thread else { return .invalid }
    return .running
  }

  /// Begin initialization only when no executor is running. This is the
  /// non-sleeping admission form: `.running` is exact evidence that another
  /// executor owned the attempt at the gate edge, consumes no fixed waiter
  /// slot and publishes no donation because this caller never joins the
  /// waiting population. `.execute` carries exactly the same ownership
  /// obligation as `begin`: the caller must finish or abandon the attempt.
  @_semantics("tarwin.context.any")
  public borrowing func tryBegin(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> OnceTryBeginResult {
    guard thread != 0, context != 0 else { return .invalid }
    gate.lock(pause: pause)
    let result = tryBeginLocked(thread: thread, context: context, precedence: precedence)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `tryBegin`; only the queue gate is inside the
  /// mask. Admission never queues, so no scheduler parking or cancellation
  /// edge exists.
  @_semantics("tarwin.context.any")
  public borrowing func tryBeginInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> OnceTryBeginResult {
    guard thread != 0, context != 0 else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryBeginLocked(thread: thread, context: context, precedence: precedence)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func finishLocked(
    thread: UInt64, wake: (OnceWake) -> Void
  ) -> OnceFinishResult {
    guard queue.pointee.phase == OncePhase.running.rawValue,
      queue.pointee.executor == thread
    else { return .invalid }
    queue.pointee.phase = OncePhase.complete.rawValue
    queue.pointee.executor = 0
    queue.pointee.executorBaseContext = 0
    queue.pointee.executorBasePrecedence = 0
    queue.pointee.inheritedContext = 0
    queue.pointee.inheritedPrecedence = 0

    var woken: UInt32 = 0
    while queue.pointee.head != -1 {
      let slot = queue.pointee.head
      guard let item = detach(slot) else { break }
      woken += 1
      waiters[slot].grant = OnceGrant.complete.rawValue
      wake(OnceWake(
        ticket: OnceTicket(slot: slot, serial: item.serial, thread: item.thread),
        thread: item.thread, context: item.context, kind: .complete))
    }
    return .completed(woken: woken)
  }

  /// Publish successful initialization. Completion is permanent and grants
  /// every queued waiter completion evidence in FIFO order. `wake` runs inside
  /// the queue gate, so in kernel use it must be bounded, non-sleeping,
  /// non-faulting and non-allocating publication of already-owned scheduler
  /// state. The executor's initialization body is never inside this gate.
  @_semantics("tarwin.context.any")
  public borrowing func finish(
    pause: () -> Void = {},
    thread: UInt64, wake: (OnceWake) -> Void = { _ in }
  ) -> OnceFinishResult {
    gate.lock(pause: pause)
    let result = finishLocked(thread: thread, wake: wake)
    gate.unlock()
    return result
  }

  /// Interrupt-safe completion publication. FIFO grant creation and every
  /// wake publication remain inside the masked queue-gate section.
  @_semantics("tarwin.context.any")
  public borrowing func finishInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    wake: (OnceWake) -> Void = { _ in }
  ) -> OnceFinishResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = finishLocked(thread: thread, wake: wake)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func abandonLocked(thread: UInt64) -> OnceAbandonResult {
    guard queue.pointee.phase == OncePhase.running.rawValue,
      queue.pointee.executor == thread
    else { return .invalid }
    guard queue.pointee.head != -1 else {
      queue.pointee.phase = OncePhase.idle.rawValue
      queue.pointee.executor = 0
      queue.pointee.executorBaseContext = 0
      queue.pointee.executorBasePrecedence = 0
      queue.pointee.inheritedContext = 0
      queue.pointee.inheritedPrecedence = 0
      return .idle
    }

    let slot = queue.pointee.head
    guard let item = detach(slot) else { return .invalid }
    waiters[slot].grant = OnceGrant.execute.rawValue
    queue.pointee.executor = item.thread
    queue.pointee.executorBaseContext = item.context
    queue.pointee.executorBasePrecedence = item.precedence
    recomputeInheritedLocked()
    return .handedOff(OnceWake(
      ticket: OnceTicket(slot: slot, serial: item.serial, thread: item.thread),
      thread: item.thread, context: item.context, kind: .execute,
      inheritedContext: queue.pointee.inheritedContext,
      inheritedPrecedence: queue.pointee.inheritedPrecedence))
  }

  /// Abandon a retryable initialization attempt. This is not a cancellation
  /// of arbitrary partially committed state: the executor promises that no
  /// observable successful initialization edge was committed. If a waiter is
  /// queued, the oldest one becomes executor inside the same gate edge before
  /// its wake can be published; otherwise the once becomes idle.
  @_semantics("tarwin.context.any")
  public borrowing func abandon(
    pause: () -> Void = {}, thread: UInt64
  ) -> OnceAbandonResult {
    gate.lock(pause: pause)
    let result = abandonLocked(thread: thread)
    gate.unlock()
    return result
  }

  /// Interrupt-safe abandonment and execution handoff.
  @_semantics("tarwin.context.any")
  public borrowing func abandonInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> OnceAbandonResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = abandonLocked(thread: thread)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelLocked(
    _ ticket: OnceTicket,
    publishInheritance: (OnceOwnerState) -> Void
  ) -> OnceCancelResult {
    guard waiters[ticket.slot].serial == ticket.serial,
      waiters[ticket.slot].thread == ticket.thread
    else { return .stale }
    if waiters[ticket.slot].queued {
      guard detach(ticket.slot) != nil else { return .invalid }
      retireSlot(ticket.slot)
      if queue.pointee.phase == OncePhase.running.rawValue {
        recomputeInheritedLocked()
        publishInheritance(ownerStateLocked())
      }
      return .cancelled
    }
    switch waiters[ticket.slot].grant {
    case OnceGrant.complete.rawValue:
      retireSlot(ticket.slot)
      return .complete
    case OnceGrant.execute.rawValue:
      retireSlot(ticket.slot)
      return .execute
    default:
      return .stale
    }
  }

  /// Resolve timeout or cancellation of one committed wait. Removal means the
  /// cancellation won. `.complete` or `.execute` means the grant edge won
  /// first; the grant is consumed by this call, so fixed storage becomes
  /// reusable without erasing the outcome. Successful cancellation publishes
  /// the executor's exact post-removal inheritance inside the same gate.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {},
    _ ticket: OnceTicket,
    publishInheritance: (OnceOwnerState) -> Void = { _ in }
  ) -> OnceCancelResult {
    guard waiters.indices.contains(ticket.slot) else { return .invalid }
    gate.lock(pause: pause)
    let result = cancelLocked(ticket, publishInheritance: publishInheritance)
    gate.unlock()
    return result
  }

  /// Interrupt-safe cancellation and grant consumption.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: OnceTicket,
    publishInheritance: (OnceOwnerState) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> OnceCancelResult {
    guard waiters.indices.contains(ticket.slot) else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = cancelLocked(ticket, publishInheritance: publishInheritance)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func consumeLocked(_ ticket: OnceTicket) -> OnceConsumeResult {
    guard waiters[ticket.slot].serial == ticket.serial,
      waiters[ticket.slot].thread == ticket.thread
    else { return .stale }
    switch waiters[ticket.slot].grant {
    case OnceGrant.complete.rawValue:
      retireSlot(ticket.slot)
      return .complete
    case OnceGrant.execute.rawValue:
      retireSlot(ticket.slot)
      return .execute
    default:
      return .notGranted
    }
  }

  /// Consume the wake grant of a thread that has resumed as owner of this
  /// exact ticket. A queued or cancelled ticket is `.notGranted`; a stale or
  /// foreign ticket is `.stale`. Repeating consumption carries no second
  /// notification and never disturbs a successor use because the serial is
  /// validated before the grant bits are read.
  @_semantics("tarwin.context.any")
  public borrowing func consumeGrant(
    pause: () -> Void = {}, _ ticket: OnceTicket
  ) -> OnceConsumeResult {
    guard waiters.indices.contains(ticket.slot) else { return .invalid }
    gate.lock(pause: pause)
    let result = consumeLocked(ticket)
    gate.unlock()
    return result
  }

  /// Interrupt-safe owner-side grant consumption.
  @_semantics("tarwin.context.any")
  public borrowing func consumeGrantInterrupts(
    pause: () -> Void = {},
    _ ticket: OnceTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> OnceConsumeResult {
    guard waiters.indices.contains(ticket.slot) else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = consumeLocked(ticket)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  /// Exact number of waiters still queued. Granted but unconsumed slots are
  /// not queued; they remain unavailable capacity until consumption.
  @_semantics("tarwin.context.any")
  public borrowing func queuedCount() -> Int {
    gate.lock()
    defer { gate.unlock() }
    return queue.pointee.queuedTotal
  }

  @_semantics("tarwin.context.any")
  public borrowing func queuedCountInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Int {
    let ticket = gate.lockInterrupts(mask: mask)
    let count = queue.pointee.queuedTotal
    gate.unlockInterrupts(ticket, restore: restore)
    return count
  }

  @_semantics("tarwin.context.any")
  public borrowing func isComplete() -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return queue.pointee.phase == OncePhase.complete.rawValue
  }

  @_semantics("tarwin.context.any")
  public borrowing func isCompleteInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let ticket = gate.lockInterrupts(mask: mask)
    let complete = queue.pointee.phase == OncePhase.complete.rawValue
    gate.unlockInterrupts(ticket, restore: restore)
    return complete
  }
}

/// Completion of one scheduler-owned once park. Unlike the generic blocking
/// park end, the machine must carry the exact grant kind it correlated with
/// the ticket because execution handoff and completion impose different
/// obligations on the waiter.
public enum BlockingOnceParkEnd: Equatable, Sendable {
  case woken(OnceWakeKind)
  case timeout
  case cancelled
}

/// Completion of blocking once admission. `.execute` means the caller owns
/// the initialization attempt whether it won immediately or inherited it
/// after queueing; it must finish or abandon it. `.complete` means successful
/// initialization is visible and no executor duty exists.
public enum BlockingOnceEnd: Equatable, Sendable {
  case execute
  case complete
  case timeout
  case cancelled
  case full
  case invalid
}

/// Completion of one scoped initialization execution. `.executed` means this
/// call owned the executor duty, ran its initialization body exactly once and
/// published permanent completion before returning. `.complete` means the
/// initialization was already or became complete without this call running a
/// body. Timeout, cancellation, fixed-capacity and identity evidence preserve
/// the underlying blocking admission exactly and mean no body ran in this
/// call. A body error is not one of these cases: the attempt is abandoned
/// first and the body's exact error then escapes.
public enum BlockingOnceExecutionResult: Equatable, Sendable {
  case executed
  case complete
  case timeout
  case cancelled
  case full
  case invalid
}

/// Completion of one scoped nonblocking initialization execution.
/// `.executed` means this call became executor without queueing, ran its
/// initialization body exactly once and published permanent completion
/// before returning. `.complete` means permanent completion was already
/// visible at admission. `.running` means another executor owned the attempt
/// at the admission edge; no waiter was manufactured and the body did not
/// run. `.invalid` is malformed identity or reentrant executor evidence.
/// A body error is not one of these cases: the attempt is abandoned first
/// and the body's exact error then escapes.
public enum BlockingOnceTryExecutionResult: Equatable, Sendable {
  case executed
  case complete
  case running
  case invalid
}

/// Scheduler boundary for blocking `KernelOnce` admission. The same machine
/// rules as the other blocking adapters apply: park is thread-context work,
/// the primitive resolves timeout against grant after the machine resumes,
/// and inheritance publication inside the gate is bounded fixed work.
public protocol OnceBlockingMachine: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func parkOnce(_ ticket: OnceTicket, deadline: UInt64) -> BlockingOnceParkEnd
  @_semantics("tarwin.context.any")
  mutating func wakeOnce(_ wake: OnceWake)
  @_semantics("tarwin.context.any")
  mutating func donateOnce(_ donation: OnceDonation)
  @_semantics("tarwin.context.any")
  mutating func publishOnceInheritance(_ state: OnceOwnerState)
}

extension KernelOnce {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: OnceBlockingMachine>(
    _ result: OnceBeginResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingOnceEnd {
    switch result {
    case .execute: return .execute
    case .complete: return .complete
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket, donation: let donation):
      if let donation { machine.donateOnce(donation) }
      switch machine.parkOnce(ticket, deadline: deadline) {
      case .woken(let kind):
        // The scheduler has already matched this exact ticket. Consumption
        // validates both the grant and the evidence kind rather than trusting
        // a stale or miscorrelated token; mismatch is machine/protocol
        // corruption and cannot be treated as timeout.
        switch consumeGrant(pause: pause, ticket) {
        case .complete: return kind == .complete ? .complete : .invalid
        case .execute: return kind == .execute ? .execute : .invalid
        case .notGranted, .stale, .invalid: return .invalid
        }
      case .timeout:
        let outcome = cancel(pause: pause, ticket) { state in
          machine.publishOnceInheritance(state)
        }
        switch outcome {
        case .cancelled: return .timeout
        case .complete: return .complete
        case .execute: return .execute
        case .stale, .invalid: return .invalid
        }
      case .cancelled:
        let outcome = cancel(pause: pause, ticket) { state in
          machine.publishOnceInheritance(state)
        }
        switch outcome {
        case .cancelled: return .cancelled
        case .complete: return .complete
        case .execute: return .execute
        case .stale, .invalid: return .invalid
        }
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: OnceBlockingMachine>(
    _ result: OnceBeginResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingOnceEnd {
    switch result {
    case .execute: return .execute
    case .complete: return .complete
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket, donation: let donation):
      if let donation { machine.donateOnce(donation) }
      switch machine.parkOnce(ticket, deadline: deadline) {
      case .woken(let kind):
        switch consumeGrantInterrupts(pause: pause, ticket, mask: mask, restore: restore) {
        case .complete: return kind == .complete ? .complete : .invalid
        case .execute: return kind == .execute ? .execute : .invalid
        case .notGranted, .stale, .invalid: return .invalid
        }
      case .timeout:
        let outcome = cancelInterrupts(
          pause: pause,
          ticket,
          publishInheritance: { state in machine.publishOnceInheritance(state) },
          mask: mask, restore: restore)
        switch outcome {
        case .cancelled: return .timeout
        case .complete: return .complete
        case .execute: return .execute
        case .stale, .invalid: return .invalid
        }
      case .cancelled:
        let outcome = cancelInterrupts(
          pause: pause,
          ticket,
          publishInheritance: { state in machine.publishOnceInheritance(state) },
          mask: mask, restore: restore)
        switch outcome {
        case .cancelled: return .cancelled
        case .complete: return .complete
        case .execute: return .execute
        case .stale, .invalid: return .invalid
        }
      }
    }
  }

  /// Begin initialization, sleeping behind the current executor when needed.
  /// Completion and execution handoff are grant edges inside the primitive;
  /// timeout or cancellation is resolved only after the machine resumes. A
  /// losing timeout therefore still returns `.complete` or `.execute` when
  /// the once had already granted that exact ticket.
  @_semantics("tarwin.context.any")
  public borrowing func beginBlocking<M: OnceBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingOnceEnd {
    let admission = begin(
      pause: pause, thread: thread, context: context, precedence: precedence)
    return finishBlockingAdmission(
      admission, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe admission/cancellation form of `beginBlocking`. The
  /// scheduler park remains outside the architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func beginBlockingInterrupts<M: OnceBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingOnceEnd {
    let admission = beginInterrupts(
      pause: pause,
      thread: thread, context: context, precedence: precedence,
      mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      admission, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Publish completion and route every frozen wake through the machine.
  @_semantics("tarwin.context.any")
  public borrowing func finishBlocking<M: OnceBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M
  ) -> OnceFinishResult {
    finish(pause: pause, thread: thread) { wake in
      machine.wakeOnce(wake)
    }
  }

  /// Interrupt-safe completion publication routed through the machine.
  @_semantics("tarwin.context.any")
  public borrowing func finishBlockingInterrupts<M: OnceBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> OnceFinishResult {
    finishInterrupts(pause: pause, thread: thread, mask: mask, restore: restore) { wake in
      machine.wakeOnce(wake)
    }
  }

  /// Abandon a retryable attempt. If this hands execution to a waiter, the
  /// returned wake evidence is what the machine must publish for that exact
  /// thread.
  @_semantics("tarwin.context.any")
  public borrowing func abandonBlocking<M: OnceBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M
  ) -> OnceAbandonResult {
    let result = abandon(pause: pause, thread: thread)
    if case .handedOff(let wake) = result { machine.wakeOnce(wake) }
    return result
  }

  /// Interrupt-safe retryable abandonment routed through the machine.
  @_semantics("tarwin.context.any")
  public borrowing func abandonBlockingInterrupts<M: OnceBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> OnceAbandonResult {
    let result = abandonInterrupts(
      pause: pause, thread: thread, mask: mask, restore: restore)
    if case .handedOff(let wake) = result { machine.wakeOnce(wake) }
    return result
  }

  /// Execute one complete initialization attempt as a scoped scheduler-boundary
  /// composition. Admission is exactly `beginBlocking`: immediate executors,
  /// waiters whose completion grants win, and waiters whose execution handoff
  /// wins all preserve their existing evidence. Only `.execute` enters the
  /// body. The body runs outside every primitive queue gate; the state
  /// machine itself still contains no initialization policy.
  ///
  /// A body that returns normally is publication authority: completion is
  /// finished and all frozen waiter wakes are routed through the machine
  /// before `.executed` returns. A throwing body is a retryable uncommitted
  /// attempt by contract. Its abandonment is published before the same error
  /// escapes, so the oldest queued waiter can already have inherited executor
  /// duty; exactly-once success is still not complete until some executor's
  /// body returns normally. The body must therefore roll back or never commit
  /// every partial initialization edge before throwing. Finish or abandonment
  /// evidence contradicting the executor duty proven by admission is primitive
  /// ownership corruption rather than initialization evidence and traps.
  @_semantics("tarwin.context.any")
  public borrowing func executeBlocking<M: OnceBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceExecutionResult {
    switch beginBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine)
    {
    case .execute:
      break
    case .complete:
      return .complete
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }

    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        switch abandonBlocking(thread: thread, pause: pause, machine: &machine) {
        case .idle, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped once abandonment contradicted proven executor ownership")
        }
      }
    }
    try body()
    bodySucceeded = true

    switch finishBlocking(thread: thread, pause: pause, machine: &machine) {
    case .completed:
      return .executed
    case .invalid:
      preconditionFailure("scoped once completion contradicted proven executor ownership")
    }
  }

  /// Execute one initialization attempt only when executor admission is
  /// immediately available. `tryBegin` never queues: `.complete`, `.running`
  /// and `.invalid` are exact nonblocking evidence and run no body. A won
  /// `.execute` carries the same scoped publication contract as
  /// `executeBlocking`: normal return publishes permanent completion through
  /// the machine, while a throw is a retryable uncommitted attempt whose
  /// abandonment is routed through the machine before the error escapes. The
  /// body must therefore roll back or never commit every partial
  /// initialization edge before throwing. Other threads may queue behind the
  /// body even though this executor did not, so completion and abandonment
  /// use the scheduler-boundary forms rather than raw primitive publication.
  /// Evidence contradicting the executor duty proven by admission is
  /// ownership corruption and traps.
  @_semantics("tarwin.context.any")
  public borrowing func tryExecuteBlocking<M: OnceBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceTryExecutionResult {
    switch tryBegin(
      pause: pause, thread: thread, context: context, precedence: precedence)
    {
    case .execute:
      break
    case .complete:
      return .complete
    case .running:
      return .running
    case .invalid:
      return .invalid
    }

    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        switch abandonBlocking(thread: thread, pause: pause, machine: &machine) {
        case .idle, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped once try abandonment contradicted proven executor ownership")
        }
      }
    }
    try body()
    bodySucceeded = true

    switch finishBlocking(thread: thread, pause: pause, machine: &machine) {
    case .completed:
      return .executed
    case .invalid:
      preconditionFailure("scoped once try completion contradicted proven executor ownership")
    }
  }

  /// Interrupt-safe form of `tryExecuteBlocking`. Nonblocking admission,
  /// completion publication and retryable abandonment use independent masked
  /// queue-gate intervals. There is no scheduler park to mask, and the
  /// arbitrary initialization body is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func tryExecuteBlockingInterrupts<M: OnceBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceTryExecutionResult {
    switch tryBeginInterrupts(
      pause: pause,
      thread: thread, context: context, precedence: precedence,
      mask: mask, restore: restore)
    {
    case .execute:
      break
    case .complete:
      return .complete
    case .running:
      return .running
    case .invalid:
      return .invalid
    }

    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        switch abandonBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .idle, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped once try abandonment contradicted proven executor ownership")
        }
      }
    }
    try body()
    bodySucceeded = true

    switch finishBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .completed:
      return .executed
    case .invalid:
      preconditionFailure("scoped once try completion contradicted proven executor ownership")
    }
  }

  /// Interrupt-safe form of `executeBlocking`. Admission, cancellation
  /// resolution, completion publication and retryable abandonment use the
  /// primitive's masked gate forms, but the scheduler park and the caller's
  /// initialization body remain outside the architecture mask. Masking an
  /// arbitrary initialization body would export unbounded nonblocking work
  /// into interrupt latency and is not needed for primitive state integrity:
  /// executor ownership is thread-context duty, while interrupt-driven wake
  /// or cancellation operations serialize only through the masked gate edges.
  @_semantics("tarwin.context.any")
  public borrowing func executeBlockingInterrupts<M: OnceBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceExecutionResult {
    switch beginBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .execute:
      break
    case .complete:
      return .complete
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }

    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        switch abandonBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .idle, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped once abandonment contradicted proven executor ownership")
        }
      }
    }
    try body()
    bodySucceeded = true

    switch finishBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .completed:
      return .executed
    case .invalid:
      preconditionFailure("scoped once completion contradicted proven executor ownership")
    }
  }
}
