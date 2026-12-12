import TarwinIPCChannels
import TarwinObject
import TarwinSched

/// The scheduler boundary a port-completion lending composition needs.
///
/// `thread` is the calling thread as the scheduler names it. `withPropagation`
/// runs its body under the scheduler's propagation lock; the first closure
/// reads a thread's own class (never an inherited one), and the second
/// installs a thread's propagated class and reports whether the scheduler
/// accepted it. This is the same boundary `ServiceCallMachine` exposes in the
/// native kernel, named here so user-space and trap-layer compositions do not
/// need the service-call protocol.
public protocol PortCompletionLendingMachine {
  /// The calling thread, as the scheduler names it.
  @_semantics("tarwin.context.any") var thread: UInt64 { get }

  /// Run `body` on the scheduler's propagation graph under its lock. Called
  /// under a port lock on the enrollment path, so the implementation takes
  /// only the scheduler's propagation lock and never a port or object lock.
  @_semantics("tarwin.context.any") func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R
}

/// The scheduler ticket of a port wait whose blocked thread is enrolled for
/// completion lending. The base ticket is passed through unchanged; the
/// thread identity is kept beside it so the lending record is removed exactly
/// once when the terminal park returns.
public struct PortCompletionLendingTicket<Base> {
  let base: Base
  let waiter: UInt64
}

/// A `PortWaitScheduler` that records every blocked port waiter in a pinned
/// `PortCompletionWaits` table before enrolling the waiter in the base
/// scheduler (Tarwin §12.2 rule 3, §16.3; decision IP-051).
///
/// This is the port half of completion lending. Enrollment and the lending
/// record are atomic for callers because both happen while the caller holds
/// the observed port's lock: if the base scheduler cannot enroll the thread,
/// the lending record is rolled back before the failure leaves this type. A
/// terminal `parkWaiter` removes the lending record exactly once, whether the
/// wait was woken, timed out or cancelled. `passWake` does not remove it:
/// the terminal park already did, and passing the wake on must not reinstall
/// or detach a record.
///
/// The work half is explicit: a composition calls `beginWork` when a known
/// thread starts an operation that will complete on a port (for an
/// asynchronous Service call, when the server dequeues its request), and
/// `endWork` when that completion is posted, cancelled or failed. Work with
/// no known thread yet is not recorded and therefore lends nothing, exactly
/// as IP-051 states. `releaseOwner` must run before an owner thread leaves
/// the scheduler.
///
/// Storage is not allocated here. `waits` names pinned storage initialized
/// once by the caller and is only touched under the scheduler propagation
/// lock, so no second lock sits inside the port lock order. Lending-table
/// exhaustion fails enrollment closed: a fixed kernel that cannot represent
/// the wait cannot promise its scheduling semantics, and the caller reports
/// the same resource failure as an unavailable base waiter slot.
@safe
public struct PortCompletionLending<
  Base: PortWaitScheduler, Machine: PortCompletionLendingMachine
>: PortWaitScheduler {
  public typealias Ticket = PortCompletionLendingTicket<Base.Ticket>

  /// The waiter implementation that owns sleep tickets and thread switches.
  public var base: Base
  /// The calling thread and scheduler propagation boundary.
  public var machine: Machine
  /// Pinned completion-lending table storage that outlives this value.
  public let waits: UnsafeMutablePointer<PortCompletionWaits>

  /// `base` owns waiting; `machine` owns the propagation lock and thread
  /// identities; `waits` is pinned storage initialized as a
  /// `PortCompletionWaits` before this value is first used.
  // Invariant: The caller's promise above, taken once. Every access to
  // `waits` in this type is inside `machine.withPropagation`.
  @_semantics("tarwin.context.any")
  public init(
    base: Base, machine: Machine, waits: UnsafeMutablePointer<PortCompletionWaits>
  ) {
    self.base = base
    self.machine = machine
    unsafe self.waits = waits
  }

  /// Remove the waiter record after a failed base enrollment or a terminal
  /// park. The result is deliberately discarded: the table and graph may
  /// already be inconsistent through a refused scheduler update, but the
  /// waiter slot itself must still be released.
  // Invariant: `waits` is the pinned table the initializer was promised and
  // this call runs under no lock the propagation lock cannot sit beneath.
  @_semantics("tarwin.context.any")
  private mutating func removeWaiter(_ waiter: UInt64) {
    let waits = unsafe self.waits
    _ = machine.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.unblock(
        waiter: waiter, graph: &graph, baseClass: baseClass, apply: apply)
    }
  }

  /// Enroll the calling thread after recording it as a port waiter. Lending
  /// capacity is checked first so a base ticket is not leaked when fixed
  /// lending storage is full; conversely a base enrollment failure rolls the
  /// lending record back. Both operations happen under the caller's port lock.
  // Invariant: As for `removeWaiter`. `port` is the live port whose lock the
  // caller holds; a `name` form pins the object through that handle while the
  // base scheduler arms its cancellation path.
  @_semantics("tarwin.context.any")
  private mutating func enroll(
    named name: UInt64?, on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? {
    let waiter = machine.thread
    guard waiter != 0 else { return nil }
    let koid = unsafe port.pointee.koid
    let waits = unsafe self.waits
    let admission = machine.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.block(
        port: koid, waiter: waiter, graph: &graph, baseClass: baseClass, apply: apply)
    }
    switch admission {
    case .done, .inconsistent: break
    case .invalid, .duplicate, .noSpace, .absent: return nil
    }
    let enrolled: Base.Ticket?
    if let name {
      enrolled = unsafe base.enrollWaiter(named: name, on: port, deadline: deadline, now: now)
    } else {
      enrolled = unsafe base.enrollWaiter(on: port, deadline: deadline, now: now)
    }
    guard let enrolled else {
      removeWaiter(waiter)
      return nil
    }
    return Ticket(base: enrolled, waiter: waiter)
  }

  /// Enroll a waiter that cannot be cancelled by handle close. Compositions
  /// that can name the waiting handle use the named form instead; both forms
  /// take part in the same completion-lending record.
  @_semantics("tarwin.context.any")
  public mutating func enrollWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? {
    unsafe enroll(named: Optional<UInt64>.none, on: port, deadline: deadline, now: now)
  }

  /// Enroll a waiter pinned to the handle name it waits through. The lending
  /// record is installed before the base sleep ticket, then rolled back if
  /// that ticket cannot be installed.
  @_semantics("tarwin.context.any")
  public mutating func enrollWaiter(
    named name: UInt64, on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? {
    unsafe enroll(named: name, on: port, deadline: deadline, now: now)
  }

  /// Forward the base scheduler's handle-name pin while adapting enrollment
  /// through this scheduler's ticket type. The lending record is still
  /// installed before the base sleep ticket, now without opening a second
  /// handle pin beneath the port lock.
  // Invariant: As for `enroll`. `machine` and `waits` are copied before the
  // base pin scope so the adapted enrollment does not re-enter this value
  // while `base` is borrowed.
  @_semantics("tarwin.context.any")
  public mutating func withPinnedWaiter<Outcome>(
    named name: UInt64,
    _ body: (
      UnsafePointer<ObjectHeader>?,
      (UnsafePointer<ObjectHeader>, UInt64, UInt64) -> Ticket?
    ) -> Outcome
  ) -> PortWaitPin<Outcome> {
    let machine = self.machine
    let waits = unsafe self.waits
    func remove(_ waiter: UInt64) {
      _ = machine.withPropagation { graph, baseClass, apply in
        unsafe waits.pointee.unblock(
          waiter: waiter, graph: &graph, baseClass: baseClass, apply: apply)
      }
    }
    return unsafe base.withPinnedWaiter(named: name) { object, baseEnroll in
      let enroll: (UnsafePointer<ObjectHeader>, UInt64, UInt64) -> Ticket? = {
        port, deadline, now in
        let waiter = machine.thread
        guard waiter != 0 else { return nil }
        let koid = unsafe port.pointee.koid
        let admission = machine.withPropagation { graph, baseClass, apply in
          unsafe waits.pointee.block(
            port: koid, waiter: waiter, graph: &graph, baseClass: baseClass, apply: apply)
        }
        switch admission {
        case .done, .inconsistent: break
        case .invalid, .duplicate, .noSpace, .absent: return nil
        }
        guard let enrolled = unsafe baseEnroll(port, deadline, now) else {
          remove(waiter)
          return nil
        }
        return Ticket(base: enrolled, waiter: waiter)
      }
      return unsafe body(object, enroll)
    }
  }

  /// Park an enrolled waiter exactly once. However the sleep ends, the
  /// thread is then no longer a port waiter and its lending record is removed
  /// before the terminal result is returned.
  @_semantics("tarwin.context.any")
  public mutating func parkWaiter(_ ticket: Ticket) -> PortWaitEnd {
    let end = base.parkWaiter(ticket.base)
    removeWaiter(ticket.waiter)
    return end
  }

  /// Pass a wake to the next sleeper. This changes nothing in the lending
  /// table: the terminal park of the passing waiter already removed its record,
  /// and a new sleep enrolls a new one.
  @_semantics("tarwin.context.any")
  public mutating func passWake(_ ticket: Ticket) {
    base.passWake(ticket.base)
  }

  /// Record that thread `owner` started work on `(source, operation)` whose
  /// completion will be posted to `port`. The call is made under the caller's
  /// propagation lock boundary and costs only the pairings that change.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func beginWork(
    port: UInt64, source: UInt64, operation: UInt64, owner: UInt64
  ) -> PortCompletionWaitResult {
    let waits = unsafe self.waits
    let result = machine.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.beginWork(
        port: port, source: source, operation: operation, owner: owner,
        graph: &graph, baseClass: baseClass, apply: apply)
    }
    return result
  }

  /// Convenience form of `beginWork` for the calling thread.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func beginWork(
    port: UInt64, source: UInt64, operation: UInt64
  ) -> PortCompletionWaitResult {
    beginWork(port: port, source: source, operation: operation, owner: machine.thread)
  }

  /// Record that `(port, source, operation)` completed, was cancelled or
  /// failed. Ending unknown work is a no-op as in the underlying table, so
  /// duplicate terminal paths do not lend twice or release another
  /// operation's owner.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func endWork(
    port: UInt64, source: UInt64, operation: UInt64
  ) -> PortCompletionWaitResult {
    let waits = unsafe self.waits
    let result = machine.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.endWork(
        port: port, source: source, operation: operation,
        graph: &graph, baseClass: baseClass, apply: apply)
    }
    return result
  }

  /// The calling waiter's own class changed while it remains blocked.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func reclassify(waiter: UInt64) -> PortCompletionWaitResult {
    let waits = unsafe self.waits
    let result = machine.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.reclassify(
        waiter: waiter, graph: graph, baseClass: baseClass, apply: apply)
    }
    return result
  }

  /// Detach every operation owned by a thread that is leaving the scheduler.
  /// This does not end the operations: another worker can still complete
  /// them, but the exiting thread can no longer be raised.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func releaseOwner(_ owner: UInt64) -> Int? {
    let waits = unsafe self.waits
    let result = machine.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.releaseOwner(
        owner, graph: &graph, baseClass: baseClass, apply: apply)
    }
    return result
  }
}
