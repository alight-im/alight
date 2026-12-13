import Synchronization

/// Admission of one thread to its parker.
public enum ParkAdmission: Equatable {
  /// An unpark token was already present and was consumed; the thread does
  /// not sleep.
  case notified
  /// No token was present under the queue gate. The scheduler owns this exact
  /// ticket's block transition.
  case queued(ParkTicket)
  /// A timed admission's deadline fired before its block was committed. No
  /// ticket exists and any token remains owned by the usual token protocol.
  case timedOut
  case full
  case invalid
}

/// One parked wait. The wrapped queue ticket is opaque outside the parking
/// implementation; equality is still exact for scheduler and timer paths.
public struct ParkTicket: Equatable, Sendable {
  public let slot: Int
  let edge: EdgeWaitTicket

  @_semantics("tarwin.context.any")
  init(_ edge: EdgeWaitTicket) {
    self.slot = edge.slot
    self.edge = edge
  }
}

public struct ParkUnparkOutcome: Equatable, Sendable {
  /// Whether a token was already present. Unpark notifications coalesce, so a
  /// true answer is not a lost-notification error by itself.
  public let tokenWasPresent: Bool
  /// Whether the unpark dequeued a sleeper after publishing its token.
  public let woken: UInt32

  @_semantics("tarwin.context.any")
  public init(tokenWasPresent: Bool, woken: UInt32) {
    self.tokenWasPresent = tokenWasPresent
    self.woken = woken
  }
}

public enum ParkFinish: Equatable {
  /// Timeout or cancellation removed a still-queued wait. `tokenLeft` says
  /// whether a concurrent unpark publication was present at this completion's
  /// token sample; it must never be consumed as part of the timed-out wait. A
  /// publication after that sample is equally reserved for the next park.
  case ended(tokenLeft: Bool)
  /// The wait had already been woken. `tokenConsumed` reports whether this
  /// completion consumed the token evidence; false means the woken owner's
  /// terminal path consumed it first. Either way exactly one consumption has
  /// occurred and no second notification may be inferred.
  case notified(tokenConsumed: Bool)
  case stale
  case invalid
}

/// Owner-side completion of one parked wake. `edge` is the wait queue's exact
/// consumption state; `tokenConsumed` says whether this path won the atomic
/// consumption of the coalesced unpark token. A false token answer after a
/// consumed wake means a racing terminal path consumed it first, never that
/// the notification was lost.
public struct ParkWakeConsumption: Equatable, Sendable {
  public let edge: EdgeWakeConsumeResult
  public let tokenConsumed: Bool

  @_semantics("tarwin.context.any")
  public init(edge: EdgeWakeConsumeResult, tokenConsumed: Bool) {
    self.edge = edge
    self.tokenConsumed = tokenConsumed
  }
}

/// Result of a scoped nonblocking park-token observation section.
/// `.notified` means one present unpark token was consumed exactly once
/// before the body ran as that notification's consumer. `.unavailable` means
/// no token was present at the atomic admission edge; the scope manufactured
/// no queued ticket and ran no body. A throwing body has no compensation
/// publication: token ownership had already transferred, and republishing
/// would manufacture a notification the unpark owner did not publish.
public enum ThreadParkScopedTryParkResult<R: ~Copyable>: ~Copyable {
  case notified(R)
  case unavailable
}

/// Race-exact per-thread parking over one edge wait queue.
///
/// The parker implements the kernel side of park/unpark without turning every
/// park into a wait-on-address system call:
///
/// * at most one token exists; multiple unparks before a park coalesce;
/// * an unpark before park is consumed by that park without sleeping;
/// * an unpark racing admission cannot be lost;
/// * a timeout or cancellation that loses to a wake observes notification,
///   while one that wins leaves any concurrently published token for the next
///   park;
/// * `tryPark` observes empty-token evidence without manufacturing a queued
///   ticket for a caller that cannot sleep.
///
/// The race rule comes from one ordering, not from a retry loop. `unpark`
/// publishes the token with release ordering and then enters the wait queue's
/// wake critical section. Admission samples and consumes the token inside that
/// same queue gate. If wake's critical section is first, admission observes
/// the token; if admission is first, wake's scan observes the queued sleeper.
/// A token store may occur between admission's first false sample and its
/// insertion only while the unpark's wake is still locked out, so that wake
/// necessarily reaches the inserted sleeper.
///
/// One parker belongs to one thread at a time. Every wake snapshot carries
/// the token publication's generation, and terminal paths consume exactly
/// that generation through one atomic compare-exchange. Owner consumption and
/// a losing timeout or cancellation can therefore resolve their race in either
/// order without either path consuming an independent successor unpark that
/// was published before the fixed queue slot was re-armed. No unrelated thread
/// may consume the owner's token. The queue itself is caller-pinned and
/// fixed-capacity, normally one sleeper. The scheduler performs the actual
/// block and ready transitions.
///
/// The caller's bounded architecture `pause` shapes only real non-sleeping
/// contention retries: a lost lock-free token compare-exchange and a lost edge
/// queue gate retry. It never represents parking, never runs on an uncontended
/// fast path and cannot alter token coalescing, FIFO wake order or the
/// exactly-once terminal race. Interrupt forms keep queue-gate retries inside
/// the caller's mask. Token retries keep the token sample's existing position:
/// the first atomic-token fast path remains outside the mask, while a sample
/// already belonging to the edge queue's masked two-phase admission remains
/// inside that bounded section.
public struct ThreadParker: ~Copyable {
  /// Publication generation in bits 1...63 and presence in bit zero. Keeping
  /// the generation in the consumed state means the next unpark after
  /// consumption receives a new generation; comparing an exact generation is
  /// what prevents a late terminal path from consuming a successor token.
  /// The modular generation space needs no scan or allocation, and ambiguity
  /// would require 2^63 independent publications against one parker.
  private let token = Atomic<UInt64>(0)
  private let queue: KernelEdgeWaitQueue

  @_semantics("tarwin.context.any")
  public init(queue: consuming KernelEdgeWaitQueue) {
    self.queue = consume queue
  }

  /// Consume whichever token generation is currently present. Admission uses
  /// this form because it is the owner observing a notification, not resolving
  /// the terminal race of one already-published wake.
  @_semantics("tarwin.context.any")
  private borrowing func consumeToken(pause: () -> Void) -> Bool {
    while true {
      let current = token.load(ordering: .acquiring)
      guard current & 1 != 0 else { return false }
      if token.compareExchange(
        expected: current, desired: current & ~UInt64(1), ordering: .acquiringAndReleasing
      ).exchanged { return true }
      pause()
    }
  }

  /// Consume exactly the publication generation carried by one wake snapshot.
  /// A successor unpark necessarily has another generation, so a terminal path
  /// that lost exactly-once consumption cannot eat that successor merely
  /// because it runs before the fixed edge slot is re-armed.
  @_semantics("tarwin.context.any")
  private borrowing func consumeToken(generation: UInt64) -> Bool {
    let occupied = (generation &<< 1) | 1
    return token.compareExchange(
      expected: occupied, desired: generation &<< 1, ordering: .acquiringAndReleasing
    ).exchanged
  }

  /// Publish a token and answer whether one was already present together with
  /// the exact generation to freeze into any wake snapshot. Coalesced unparks
  /// share the present generation. The generation is retained after
  /// consumption, so the next publication is distinct without a second word or
  /// allocation.
  @_semantics("tarwin.context.any")
  private borrowing func publishToken(
    pause: () -> Void
  ) -> (alreadyPresent: Bool, generation: UInt64) {
    while true {
      let current = token.load(ordering: .acquiring)
      if current & 1 != 0 {
        return (true, current >> 1)
      }
      let generation = (current >> 1) &+ 1
      let desired = (generation &<< 1) | 1
      if token.compareExchange(
        expected: current, desired: desired, ordering: .acquiringAndReleasing
      ).exchanged { return (false, generation) }
      pause()
    }
  }

  /// Consume a coalesced unpark token only when one is already present.
  /// This is owner-side consumption under the same one-parker/one-thread
  /// contract as the parking fast path: an unrelated thread must not use it
  /// to take a notification published for this parker's owner. False is exact
  /// empty-token evidence at the atomic sample edge: no ticket is admitted,
  /// no fixed edge-wait storage changes and no thread parameter is needed
  /// because the caller never joins the waiting population. The edge is one
  /// lock-free token publication/consumption operation rather than a
  /// queue-gate composition, so it has no separate architecture-masked form.
  @_semantics("tarwin.context.any")
  public borrowing func tryPark(pause: () -> Void = {}) -> Bool {
    consumeToken(pause: pause)
  }

  /// Run `body` once as the consumer of one already present unpark token.
  /// Empty-token evidence consumes nothing, manufactures no parked ticket and
  /// runs no body. Consumption is complete before the body because the token
  /// is the consumer work's input; a throwing body therefore cannot trigger
  /// a compensation publication without manufacturing a second notification.
  @_semantics("tarwin.context.any")
  public borrowing func withTryPark<R: ~Copyable>(
    pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> ThreadParkScopedTryParkResult<R> {
    guard tryPark(pause: pause) else { return .unavailable }
    return .notified(try body())
  }

  /// Park unless a coalesced unpark token is present. `context` is the
  /// scheduling context the queue hands back to the scheduler on wake. `pause`
  /// shapes only token compare-exchange or queue-gate contention, never the
  /// scheduler block that follows `.queued`.
  @_semantics("tarwin.context.any")
  public borrowing func park(
    pause: () -> Void = {}, thread: UInt64, context: UInt64
  ) -> ParkAdmission {
    guard thread != 0, context != 0 else { return .invalid }
    // Fast path only. A miss proves nothing because admission below samples
    // again while the queue gate serializes it against unpark's wake scan.
    if consumeToken(pause: pause) { return .notified }
    switch queue.prepare(
      pause: pause, thread: thread, context: context, selector: 0,
      sample: {
        if consumeToken(pause: pause) { return UInt64(1) }
        return nil
      }
    ) {
    case .queued(let ticket): return .queued(ParkTicket(ticket))
    case .satisfied: return .notified
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe parking for a parker whose unpark, timeout or cancellation
  /// can run in interrupt context on the same CPU. The atomic-token fast path
  /// remains outside the mask because it takes no queue gate; once admission
  /// must enter the queue, the edge queue's masked two-phase form preserves
  /// exactly the same token/insertion/commit ordering as `park`.
  @_semantics("tarwin.context.any")
  public borrowing func parkInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> ParkAdmission {
    guard thread != 0, context != 0 else { return .invalid }
    if consumeToken(pause: pause) { return .notified }
    switch queue.prepareInterrupts(
      pause: pause, thread: thread, context: context, selector: 0,
      mask: mask, restore: restore,
      sample: {
        if consumeToken(pause: pause) { return UInt64(1) }
        return nil
      }
    ) {
    case .queued(let ticket): return .queued(ParkTicket(ticket))
    case .satisfied: return .notified
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Park with a monotonic-clock deadline. The edge queue samples the token
  /// before and after insertion and the clock before insertion and before
  /// commit. A token observed at either sample completes as notification even
  /// if the clock has also reached the deadline inside the bounded arming
  /// section; a deadline already reached at entry times out before insertion.
  /// After `.queued`, the timer uses `finish(_:as:)` exactly as for `park`.
  @_semantics("tarwin.context.any")
  public borrowing func parkTimed(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, deadline: UInt64, now: () -> UInt64
  ) -> ParkAdmission {
    guard thread != 0, context != 0 else { return .invalid }
    if consumeToken(pause: pause) { return .notified }
    switch queue.prepareTimed(
      pause: pause, thread: thread, context: context, selector: 0, deadline: deadline, now: now,
      sample: {
        if consumeToken(pause: pause) { return UInt64(1) }
        return nil
      }
    ) {
    case .queued(let ticket): return .queued(ParkTicket(ticket))
    case .satisfied: return .notified
    case .timeout: return .timedOut
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe timed parking. The deadline clock and token samples stay
  /// inside the edge queue's one masked admission section, exactly as in
  /// `parkTimed`; a token observed there still wins over a deadline reached
  /// inside the same bounded commit.
  @_semantics("tarwin.context.any")
  public borrowing func parkTimedInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, deadline: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    now: () -> UInt64
  ) -> ParkAdmission {
    guard thread != 0, context != 0 else { return .invalid }
    if consumeToken(pause: pause) { return .notified }
    switch queue.prepareTimedInterrupts(
      pause: pause, thread: thread, context: context, selector: 0, deadline: deadline,
      mask: mask, restore: restore, now: now,
      sample: {
        if consumeToken(pause: pause) { return UInt64(1) }
        return nil
      }
    ) {
    case .queued(let ticket): return .queued(ParkTicket(ticket))
    case .satisfied: return .notified
    case .timeout: return .timedOut
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Publish one coalesced token and wake one queued owner, if admission had
  /// already committed one. The ready callback is the scheduler's exact wake
  /// transition; this function does not itself switch threads. `pause` shapes
  /// only token-publication or queue-gate contention and cannot alter FIFO
  /// order or notification coalescing.
  @_semantics("tarwin.context.any")
  public borrowing func unpark(
    pause: () -> Void = {}, ready: (EdgeWake) -> Void
  ) -> ParkUnparkOutcome {
    let publication = publishToken(pause: pause)
    let woken = queue.wake(
      pause: pause, count: 1, snapshot: publication.generation, ready: ready)
    return ParkUnparkOutcome(tokenWasPresent: publication.alreadyPresent, woken: woken)
  }

  /// Interrupt-safe unpark publication. Token publication is the same atomic
  /// release operation as `unpark`; masking begins only for the queue-gated
  /// FIFO wake and the scheduler ready edge it publishes.
  @_semantics("tarwin.context.any")
  public borrowing func unparkInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    ready: (EdgeWake) -> Void
  ) -> ParkUnparkOutcome {
    let publication = publishToken(pause: pause)
    let woken = queue.wakeInterrupts(
      pause: pause, count: 1, snapshot: publication.generation,
      mask: mask, restore: restore, ready: ready)
    return ParkUnparkOutcome(tokenWasPresent: publication.alreadyPresent, woken: woken)
  }

  /// Consume both halves of the wake after the scheduler has resumed the
  /// owner. `pause` shapes only a contended queue-gate entry; exact-generation
  /// token consumption remains one atomic compare-exchange. The edge ticket's
  /// slot must not become another wait before this
  /// edge, and the unpark token must be consumed exactly once. Splitting those
  /// consumes would either leak the fixed queue slot or leave a completed
  /// notification indistinguishable from one belonging to the next park.
  ///
  /// The token half is consumed by exact publication generation. This path
  /// and a losing timeout or cancellation can therefore race in either order;
  /// only the first compare-exchange consumes the wake's token. An
  /// `.alreadyConsumed` repeat carries no authority over tokens. Treating it
  /// as authority would let a delayed duplicate consume an unrelated unpark
  /// published for the successor park after the first consumption but before
  /// the fixed slot re-armed. `.stale` does not participate either, because
  /// after re-arming the ticket can no longer prove that a token belongs to
  /// its own wake rather than to the successor park.
  @_semantics("tarwin.context.any")
  public borrowing func consumeWake(
    pause: () -> Void = {}, _ ticket: ParkTicket
  ) -> ParkWakeConsumption {
    let edge = queue.consumeWake(pause: pause, ticket.edge)
    let consumedToken: Bool
    switch edge {
    case .consumed(let snapshot):
      consumedToken = consumeToken(generation: snapshot)
    case .alreadyConsumed, .notWoken, .stale, .invalid:
      consumedToken = false
    }
    return ParkWakeConsumption(edge: edge, tokenConsumed: consumedToken)
  }

  /// Interrupt-safe owner-side consumption. The queue slot transition is
  /// masked and restored first; the token compare-exchange remains an atomic
  /// operation outside the gate exactly as in the unmasked form, so no second
  /// notification can be consumed and no unrelated token becomes evidence for
  /// this wake.
  @_semantics("tarwin.context.any")
  public borrowing func consumeWakeInterrupts(
    pause: () -> Void = {},
    _ ticket: ParkTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> ParkWakeConsumption {
    let edge = queue.consumeWakeInterrupts(
      pause: pause, ticket.edge, mask: mask, restore: restore)
    let consumedToken: Bool
    switch edge {
    case .consumed(let snapshot):
      consumedToken = consumeToken(generation: snapshot)
    case .alreadyConsumed, .notWoken, .stale, .invalid:
      consumedToken = false
    }
    return ParkWakeConsumption(edge: edge, tokenConsumed: consumedToken)
  }

  /// Resolve a deadline or cancellation for a live ticket. `pause` shapes
  /// only a contended queue-gate entry. The edge queue's gate linearizes this
  /// against wake publication. A lost race consumes the
  /// notification token now; a won race deliberately leaves any token whose
  /// unpark publication lost the queue race, because that notification belongs
  /// to the owner's next park rather than to this completed one.
  @_semantics("tarwin.context.any")
  public borrowing func finish(
    pause: () -> Void = {}, _ ticket: ParkTicket, as end: EdgeWaitEnd
  ) -> ParkFinish {
    switch queue.finish(pause: pause, ticket.edge, as: end) {
    case .ended:
      return .ended(tokenLeft: token.load(ordering: .acquiring) & 1 != 0)
    case .alreadyWoken(let snapshot):
      return .notified(tokenConsumed: consumeToken(generation: snapshot))
    case .stale: return .stale
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe timeout or cancellation. The edge queue's masked gate is
  /// the same exactly-once linearization point as in `finish`; token handling
  /// stays outside the gate and follows the same won/lost-race ownership rule.
  @_semantics("tarwin.context.any")
  public borrowing func finishInterrupts(
    pause: () -> Void = {},
    _ ticket: ParkTicket, as end: EdgeWaitEnd,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> ParkFinish {
    switch queue.finishInterrupts(
      pause: pause, ticket.edge, as: end, mask: mask, restore: restore) {
    case .ended:
      return .ended(tokenLeft: token.load(ordering: .acquiring) & 1 != 0)
    case .alreadyWoken(let snapshot):
      return .notified(tokenConsumed: consumeToken(generation: snapshot))
    case .stale: return .stale
    case .invalid: return .invalid
    }
  }

  /// Diagnostic fast sample. Admission does not rely on this answer outside
  /// the queue gate; it is for assertions, statistics and tests.
  @_semantics("tarwin.context.any")
  public borrowing func hasToken() -> Bool {
    token.load(ordering: .acquiring) & 1 != 0
  }

  @_semantics("tarwin.context.any")
  public borrowing func queuedCount() -> Int {
    queue.queuedCount()
  }
}
