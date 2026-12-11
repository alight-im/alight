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
}
