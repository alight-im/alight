import TarwinSync

/// Exact scheduler evidence that one parked thread received an unpark.
///
/// The ticket is the parker's own opaque admission ticket, not the edge queue
/// ticket beneath it. Exposing only this wrapped form keeps timeout,
/// cancellation and owner-side consumption inside `ThreadParker`, where the
/// exactly-once token-generation protocol lives. `publicationGeneration` is
/// diagnostic evidence of the token publication frozen into the wake; scheduler
/// matching must use the complete ticket rather than the generation.
public struct ParkWake: Equatable, Sendable {
  public let ticket: ParkTicket
  public let thread: UInt64
  public let context: UInt64
  public let publicationGeneration: UInt64

  @_semantics("tarwin.context.any")
  public init(
    ticket: ParkTicket, thread: UInt64, context: UInt64, publicationGeneration: UInt64
  ) {
    self.ticket = ticket
    self.thread = thread
    self.context = context
    self.publicationGeneration = publicationGeneration
  }

  @_semantics("tarwin.context.any")
  init(_ wake: EdgeWake) {
    self.init(
      ticket: ParkTicket(wake.ticket), thread: wake.thread, context: wake.context,
      publicationGeneration: wake.snapshot)
  }
}

/// Result of a scoped unpark publication section. The body is the work whose
/// completion publishes one coalesced unpark token for the parker's owner; it
/// runs exactly once in every case. On normal return the body result is
/// paired with the exact deferred publication outcome: `tokenWasPresent` is
/// the coalescing evidence of whether an earlier unconsumed token already
/// existed, and `woken` is the exact count of queued owners whose FIFO wake
/// evidence reached the scheduler machine before the result escaped. When
/// the body throws, the same publication still runs before the error escapes,
/// but no result exists to carry its evidence.
///
/// Unpark publication has no refusal cases: the token protocol coalesces
/// rather than rejects repeated publication, so there is exactly one success
/// case and the outcome is the complete evidence. This is completion
/// assistance rather than admission — a composition whose failed body must
/// not notify the owner needs a different explicit state publication instead
/// of this scope.
public enum BlockingScopedUnparkResult<R: ~Copyable>: ~Copyable {
  case unparked(R, outcome: ParkUnparkOutcome)
}

/// Completion of one scheduler-composed thread park.
public enum BlockingThreadParkEnd: Equatable, Sendable {
  /// An unpark token was present before admission or the exact parked ticket
  /// was woken. Timeout or cancellation can also reach this result when the
  /// primitive proves the unpark publication won before retraction.
  case notified
  /// The deadline won before notification and removed the exact parked ticket,
  /// or timed admission proved that it had already fired before commit.
  case timeout
  /// Cancellation won before notification and removed the exact parked ticket.
  case cancelled
  /// The fixed edge-wait storage beneath the parker had no slot.
  case full
  /// The input was invalid, or the machine violated the exact-ticket/owner-
  /// consumption contract so no honest parking result exists.
  case invalid
}

/// Result of a scoped thread-park observation section. `.notified` means the
/// unpark token was already present or the exact parked ticket won its wake
/// race; in either case exactly-once token consumption — and, for a queued
/// admission, owner-side edge-slot consumption — completed before the body
/// ran once. Every other case is the exact blocking admission or machine
/// evidence and means no body ran. A throwing body escapes without
/// republishing the consumed token or synthesizing another parked ticket:
/// notification was already consumed exactly once, and compensation would
/// manufacture a second notification or reorder unrelated demand for the
/// parker's fixed storage.
public enum BlockingScopedThreadParkResult<R: ~Copyable>: ~Copyable {
  case notified(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Scheduler boundary for blocking composition of `ThreadParker`.
///
/// `parkThreadParker` is called after the primitive has committed a ticket and
/// without any parker queue gate held. It must answer `.woken` only after
/// matching this exact ticket's unpark evidence to the waiting thread. The
/// machine must not consume the edge wake, consume the token or finish the
/// primitive ticket itself: those operations decide token ownership and the
/// timeout/cancellation race, so the adapter performs them after the machine
/// resumes.
///
/// `wakeThreadParker` is invoked by unpark publication. As with edge-queue
/// wake callbacks it can occur inside the primitive gate and therefore must be
/// bounded, non-sleeping, non-faulting and non-allocating fixed work. The wake
/// carries the parker's exact opaque ticket; matching only a thread or a fixed
/// slot number is not sufficient evidence across ticket reuse.
public protocol ThreadParkerBlockingMachine: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func parkThreadParker(_ ticket: ParkTicket, deadline: UInt64) -> BlockingParkEnd
  @_semantics("tarwin.context.any")
  mutating func wakeThreadParker(_ wake: ParkWake)
}

extension ThreadParker {
  @_semantics("tarwin.context.any")
  private borrowing func consumeWokenBlockingPark(
    _ ticket: ParkTicket,
    pause: () -> Void
  ) -> BlockingThreadParkEnd {
    switch consumeWake(pause: pause, ticket).edge {
    case .consumed: return .notified
    // A correct machine cannot reach these cases after reporting exact wake
    // evidence: owner-side consumption belongs to this adapter and terminal
    // retraction is driven only after its park returns. They are composition
    // misuse evidence rather than a notification state the caller may infer.
    case .notWoken, .alreadyConsumed, .stale, .invalid: return .invalid
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func consumeWokenBlockingParkInterrupts(
    _ ticket: ParkTicket,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingThreadParkEnd {
    switch consumeWakeInterrupts(pause: pause, ticket, mask: mask, restore: restore).edge {
    case .consumed: return .notified
    case .notWoken, .alreadyConsumed, .stale, .invalid: return .invalid
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingPark(
    _ ticket: ParkTicket,
    end: BlockingParkEnd,
    pause: () -> Void
  ) -> BlockingThreadParkEnd {
    switch end {
    case .woken:
      return consumeWokenBlockingPark(ticket, pause: pause)
    case .timeout:
      switch finish(pause: pause, ticket, as: .timeout) {
      case .ended: return .timeout
      case .notified:
        return consumeWokenBlockingPark(ticket, pause: pause)
      case .stale, .invalid: return .invalid
      }
    case .cancelled:
      switch finish(pause: pause, ticket, as: .cancelled) {
      case .ended: return .cancelled
      case .notified:
        return consumeWokenBlockingPark(ticket, pause: pause)
      case .stale, .invalid: return .invalid
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingParkInterrupts(
    _ ticket: ParkTicket,
    end: BlockingParkEnd,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingThreadParkEnd {
    switch end {
    case .woken:
      return consumeWokenBlockingParkInterrupts(
        ticket, pause: pause, mask: mask, restore: restore)
    case .timeout:
      switch finishInterrupts(
        pause: pause, ticket, as: .timeout, mask: mask, restore: restore) {
      case .ended: return .timeout
      case .notified:
        return consumeWokenBlockingParkInterrupts(
          ticket, pause: pause, mask: mask, restore: restore)
      case .stale, .invalid: return .invalid
      }
    case .cancelled:
      switch finishInterrupts(
        pause: pause, ticket, as: .cancelled, mask: mask, restore: restore) {
      case .ended: return .cancelled
      case .notified:
        return consumeWokenBlockingParkInterrupts(
          ticket, pause: pause, mask: mask, restore: restore)
      case .stale, .invalid: return .invalid
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingParkAdmission<M: ThreadParkerBlockingMachine>(
    _ result: ParkAdmission,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingThreadParkEnd {
    switch result {
    case .notified: return .notified
    case .timedOut: return .timeout
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      let end = machine.parkThreadParker(ticket, deadline: deadline)
      return finishBlockingPark(ticket, end: end, pause: pause)
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingParkAdmissionInterrupts<M: ThreadParkerBlockingMachine>(
    _ result: ParkAdmission,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingThreadParkEnd {
    switch result {
    case .notified: return .notified
    case .timedOut: return .timeout
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      let end = machine.parkThreadParker(ticket, deadline: deadline)
      return finishBlockingParkInterrupts(
        ticket, end: end, pause: pause, mask: mask, restore: restore)
    }
  }

  /// Park through the scheduler unless a coalesced unpark token is already
  /// present. A queued admission is matched by exact ticket at the machine;
  /// timeout and cancellation then re-enter the primitive so the wake race is
  /// resolved at the same edge-queue gate as the unpark publication.
  @_semantics("tarwin.context.any")
  public borrowing func parkBlocking<M: ThreadParkerBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingThreadParkEnd {
    let result = park(pause: pause, thread: thread, context: context)
    return finishBlockingParkAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe admission and terminal resolution for `parkBlocking`. The
  /// scheduler park itself remains outside the architecture mask, exactly as
  /// in the other blocking synchronization adapters.
  @_semantics("tarwin.context.any")
  public borrowing func parkBlockingInterrupts<M: ThreadParkerBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingThreadParkEnd {
    let result = parkInterrupts(
      pause: pause, thread: thread, context: context, mask: mask, restore: restore)
    return finishBlockingParkAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Timed parking through the scheduler. The primitive owns the pre-commit
  /// clock edge and token samples; after commit the machine owns the monotonic
  /// deadline and this adapter resolves it exactly once through `finish`.
  @_semantics("tarwin.context.any")
  public borrowing func parkTimedBlocking<M: ThreadParkerBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64
  ) -> BlockingThreadParkEnd {
    let result = parkTimed(
      pause: pause, thread: thread, context: context, deadline: deadline, now: now)
    return finishBlockingParkAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe timed admission, parking and terminal resolution.
  @_semantics("tarwin.context.any")
  public borrowing func parkTimedBlockingInterrupts<M: ThreadParkerBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64
  ) -> BlockingThreadParkEnd {
    let result = parkTimedInterrupts(
      pause: pause, thread: thread, context: context, deadline: deadline,
      mask: mask, restore: restore, now: now)
    return finishBlockingParkAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Complete one blocking park and run `body` once only when notification
  /// was already present or the exact wake race won. By the time the body is
  /// invoked, the consumed token cannot be observed as a second notification;
  /// a queued wake's fixed edge slot has also completed owner-side
  /// consumption. Timeout, cancellation, fixed-storage exhaustion and invalid
  /// input or machine evidence run no body. A throwing body escapes without
  /// republishing the consumed token or inserting synthetic state: the wait
  /// was already resolved exactly once, and compensation would manufacture a
  /// notification the unpark owner did not publish.
  @_semantics("tarwin.context.any")
  public borrowing func withParkBlocking<M: ThreadParkerBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedThreadParkResult<R> {
    switch parkBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine)
    {
    case .notified: return .notified(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withParkBlocking`. Primitive admission,
  /// owner-side wake consumption and timeout or cancellation resolution use
  /// the underlying masked edges; the scheduler park and caller body are
  /// never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withParkBlockingInterrupts<M: ThreadParkerBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedThreadParkResult<R> {
    switch parkBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .notified: return .notified(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete one timed blocking park and run `body` once only after exact
  /// notification evidence. The primitive retains the pre-commit clock edge
  /// and token samples; after commit the machine owns the monotonic deadline.
  /// A pre-commit or post-commit timeout, cancellation, fixed-storage
  /// exhaustion and invalid input or machine evidence run no body. As in the
  /// untimed scope, a throwing body escapes without compensating mutation
  /// because notification was already consumed exactly once.
  @_semantics("tarwin.context.any")
  public borrowing func withTimedParkBlocking<M: ThreadParkerBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedThreadParkResult<R> {
    switch parkTimedBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine, now: now)
    {
    case .notified: return .notified(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTimedParkBlocking`. Timed admission,
  /// owner-side consumption and terminal resolution remain inside the
  /// primitive's masked edges; the scheduler park and arbitrary caller body
  /// remain unmasked.
  @_semantics("tarwin.context.any")
  public borrowing func withTimedParkBlockingInterrupts<M: ThreadParkerBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedThreadParkResult<R> {
    switch parkTimedBlockingInterrupts(
      pause: pause, thread: thread, context: context, deadline: deadline,
      machine: &machine, mask: mask, restore: restore, now: now)
    {
    case .notified: return .notified(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Publish a coalesced unpark token and forward exact parked-ticket evidence
  /// to the scheduler. The primitive still owns token publication, FIFO wake
  /// selection and the frozen publication generation.
  @_semantics("tarwin.context.any")
  public borrowing func unparkBlocking<M: ThreadParkerBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M
  ) -> ParkUnparkOutcome {
    unpark(pause: pause) { wake in machine.wakeThreadParker(ParkWake(wake)) }
  }

  /// Interrupt-safe unpark publication and exact scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func unparkBlockingInterrupts<M: ThreadParkerBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ParkUnparkOutcome {
    unparkInterrupts(
      pause: pause, mask: mask, restore: restore,
      ready: { wake in machine.wakeThreadParker(ParkWake(wake)) })
  }

  /// Run `body` as the work whose completion publishes one coalesced unpark
  /// token and perform that publication before returning, including when the
  /// body throws. The body runs outside every primitive gate. On normal
  /// return its value is paired with the exact outcome of the deferred
  /// publication; every woken owner's exact ticket evidence reaches the same
  /// scheduler machine before the result escapes.
  ///
  /// This does not reserve a notification before the body: unpark is an
  /// anonymous completion edge whose token protocol coalesces repeats rather
  /// than refusing them. `tokenWasPresent` in the outcome is therefore exact
  /// coalescing evidence rather than corruption. A composition whose failed
  /// body must not wake the owner publishes a different explicit state
  /// instead of using this scope.
  @_semantics("tarwin.context.any")
  public borrowing func withUnparkBlocking<M: ThreadParkerBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedUnparkResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unparkBlocking(pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    return .unparked(value, outcome: unparkBlocking(pause: pause, machine: &machine))
  }

  /// Interrupt-safe form of `withUnparkBlocking`. Token publication is the
  /// same atomic release operation as `unpark` and stays outside the mask;
  /// the mask/restore pair wraps only the queue-gated FIFO wake and the
  /// bounded in-gate scheduler forwarding. The arbitrary caller body is never
  /// architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withUnparkBlockingInterrupts<M: ThreadParkerBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedUnparkResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unparkBlockingInterrupts(
          pause: pause, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    return .unparked(
      value,
      outcome: unparkBlockingInterrupts(
        pause: pause, machine: &machine, mask: mask, restore: restore))
  }
}
