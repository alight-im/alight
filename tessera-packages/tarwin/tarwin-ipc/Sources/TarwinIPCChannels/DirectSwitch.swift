/// The scheduler boundary for Tarwin §16.4 synchronous IPC.
///
/// Tarwin IPC owns message validation, delivery atomicity, cancellation and
/// peer-death state. The scheduler owns CPU-local thread state. A conforming
/// implementation performs the direct same-CPU switch without a run-queue
/// scan and lends the caller's scheduling context to the server for exactly
/// the lifetime of one donation token.
///
/// This protocol is intentionally defined at the IPC package boundary: the
/// concrete scheduler can evolve independently, while composition links the
/// two implementations without IPC depending on scheduler internals.
public protocol DirectSwitchReceiver {
  /// KOID of the service endpoint whose server thread is parked.
  var service: UInt64 { get }
  /// KOID of the parked server thread.
  var thread: UInt64 { get }
}

/// An outstanding loan of one caller's scheduling context to one server
/// thread, as the scheduler represents it. The token is the exactly-once
/// proof of the loan: `reply` completes it, `revoke` withdraws it without a
/// reply, and either consumes it, so a late or double answer finds no
/// outstanding loan.
public protocol DirectSwitchDonation {
  associatedtype Receiver: DirectSwitchReceiver

  /// The exact receiver token consumed by this call. A donation never
  /// outlives cancellation, peer death or a successful reply.
  var receiver: Receiver { get }
  /// KOID of the thread whose scheduling context is being executed.
  var caller: UInt64 { get }
}

/// How `DirectSwitchCPU.replyAndWaitResult` ended.
///
/// This IPC-facing result is deliberately distinct from any scheduler's own
/// reply-and-wait result type: the production scheduler cannot depend on IPC,
/// so the composition edge converts its outcome into this enum.
public enum DirectSwitchReplyWait<Receiver: DirectSwitchReceiver> {
  /// `deliver` failed or the loan is not outstanding: nothing changed.
  case failed
  /// The reply is published and the caller runs, as after `reply`: the
  /// server thread is ordinarily schedulable and waits for nothing.
  case replied
  /// The reply is published, the caller runs and the server thread is
  /// parked as a receiver of the loan's service, as after `waitForService`.
  case parked(Receiver)
}

/// The scheduler operations one CPU provides to the synchronous IPC state
/// machine. Every operation is CPU-local and runs with the caller holding
/// the service lock and preemption off; implementations perform the direct
/// same-CPU switch without a run-queue scan and keep thread state consistent
/// with the exactly-once token rules each operation documents.
public protocol DirectSwitchCPU: ~Copyable {
  associatedtype Receiver: DirectSwitchReceiver
  associatedtype Donation: DirectSwitchDonation where Donation.Receiver == Receiver

  /// The thread whose user identity is executing on this CPU. During a
  /// donation this is the server thread, even though accounting remains
  /// charged to the caller's scheduling context.
  var running: UInt64 { mutating get }

  /// Park the currently running server thread for one service endpoint.
  /// The caller pins its per-thread receive area before invoking this and
  /// keeps the service lock held until the returned token is published or
  /// withdrawn. Implementations must return nil unless the running thread is
  /// eligible to receive and has no outstanding donation.
  mutating func waitForService(_ service: UInt64, now: UInt64) -> Receiver?

  /// Withdraw a still-parked receiver, making it schedulable again. Returns
  /// false when the token is stale or has already been consumed.
  mutating func withdraw(_ wait: Receiver, now: UInt64) -> Bool

  /// Consume a parked receiver and switch this CPU directly to it.
  ///
  /// `deliver` runs after all scheduler preflight and before the donation is
  /// published. If it returns false the implementation must leave both thread
  /// states exactly as they were and return nil. On success the implementation
  /// must not enqueue either thread or scan a run queue: the current scheduling
  /// slot now executes the server under the caller's donated context.
  mutating func call(
    _ service: UInt64, waiting: Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> Donation?

  /// Complete an outstanding donation after `deliver` publishes the reply.
  /// Implementations must restore control to the caller on the same CPU and
  /// make the server thread ordinarily schedulable. If `deliver` fails no
  /// scheduler or message state may change.
  mutating func reply(_ loan: Donation, now: UInt64, deliver: () -> Bool) -> Bool

  /// `reply`, leaving the server thread parked as a receiver of the service
  /// it was serving (`loan.receiver.service`) instead of schedulable: the
  /// server replied and asked to wait for its next request in one system
  /// call (IP-082), so the next call on this CPU finds it waiting without
  /// the server having run in between. The caller keeps the service lock
  /// held until the returned token is published. A scheduler without the
  /// operation replies and returns `.replied`; the server then waits when
  /// it next runs.
  ///
  /// The name ends in `Result` because a production scheduler may already
  /// have its own `replyAndWait` returning its native outcome type. The IPC
  /// boundary needs one conversion point, not a second scheduler operation
  /// with a colliding signature.
  mutating func replyAndWaitResult(_ loan: Donation, now: UInt64, deliver: () -> Bool)
    -> DirectSwitchReplyWait<Receiver>

  /// Revoke an outstanding donation without delivering a reply. This is the
  /// cancellation, deadline and peer-death path; a late reply must find no
  /// outstanding loan and cannot publish data to the caller.
  mutating func revoke(_ loan: Donation, now: UInt64) -> Bool
}

extension DirectSwitchCPU where Self: ~Copyable {
  public mutating func replyAndWaitResult(_ loan: Donation, now: UInt64, deliver: () -> Bool)
    -> DirectSwitchReplyWait<Receiver>
  {
    reply(loan, now: now, deliver: deliver) ? .replied : .failed
  }
}

/// The explicit terminal-cause form of the direct-switch boundary.
///
/// `withdraw` and `revoke` in `DirectSwitchCPU` mean an ordinary resume:
/// the state machines use them when a queued request or peer death gives the
/// waiting thread a result in memory. A scheduler that distinguishes why a
/// direct operation ended also needs the same token-consuming transitions
/// with that cause attached — notably `.deadline` when the architectural
/// timer fires and `.cancelled` when the thread is stopped. This protocol
/// names those operations without making the portable IPC state machine know
/// the scheduler's result type.
///
/// Both operations have exactly the token rules of their base counterparts:
/// they consume a still-live receiver or donation and answer false for a
/// stale token. They never create a second completion path; the value of
/// `end` only travels to the thread whose direct operation resumes.
public protocol DirectSwitchEndingCPU: DirectSwitchCPU, ~Copyable {
  associatedtype End

  /// Withdraw a still-parked receiver and make its direct operation resume
  /// with `end`.
  mutating func withdraw(_ wait: Receiver, now: UInt64, end: End) -> Bool

  /// Revoke a still-outstanding donation and make the caller's direct
  /// operation resume with `end`.
  mutating func revoke(_ loan: Donation, now: UInt64, end: End) -> Bool
}

/// A copyable direct-switch CPU handle over pinned noncopyable processor
/// state. Small `CallMachine` values can carry this handle while the state
/// itself remains in scheduler-owned storage. The handle forwards every
/// operation in place; copying it copies only the pointer-like reference,
/// never a second scheduler state.
///
/// The initializer's storage promise is the composition's: `state` is pinned,
/// initialized and exclusively owned by the scheduler for every use of the
/// handle, and operations run with preemption off exactly as they would on
/// the state itself.
@safe
public struct DirectSwitchCPUHandle<CPU: DirectSwitchCPU & ~Copyable>: DirectSwitchCPU {
  public typealias Receiver = CPU.Receiver
  public typealias Donation = CPU.Donation

  /// Pinned processor state this handle forwards to.
  public let state: UnsafeMutablePointer<CPU>

  // Invariant: The caller's pinned-storage promise above.
  @_semantics("tarwin.context.any")
  public init(state: UnsafeMutablePointer<CPU>) { unsafe self.state = state }

  public var running: UInt64 {
    @_semantics("tarwin.context.any") mutating get { unsafe state.pointee.running }
  }

  @_semantics("tarwin.context.any")
  public mutating func waitForService(_ service: UInt64, now: UInt64) -> Receiver? {
    unsafe state.pointee.waitForService(service, now: now)
  }

  @_semantics("tarwin.context.any")
  public mutating func withdraw(_ wait: Receiver, now: UInt64) -> Bool {
    unsafe state.pointee.withdraw(wait, now: now)
  }

  @_semantics("tarwin.context.any")
  public mutating func call(
    _ service: UInt64, waiting: Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> Donation? {
    unsafe state.pointee.call(service, waiting: waiting, now: now, deliver: deliver)
  }

  @_semantics("tarwin.context.any")
  public mutating func reply(_ loan: Donation, now: UInt64, deliver: () -> Bool) -> Bool {
    unsafe state.pointee.reply(loan, now: now, deliver: deliver)
  }

  @_semantics("tarwin.context.any")
  public mutating func replyAndWaitResult(
    _ loan: Donation, now: UInt64, deliver: () -> Bool
  ) -> DirectSwitchReplyWait<Receiver> {
    unsafe state.pointee.replyAndWaitResult(loan, now: now, deliver: deliver)
  }

  @_semantics("tarwin.context.any")
  public mutating func revoke(_ loan: Donation, now: UInt64) -> Bool {
    unsafe state.pointee.revoke(loan, now: now)
  }
}

extension DirectSwitchCPUHandle: DirectSwitchEndingCPU
where CPU: DirectSwitchEndingCPU, CPU: ~Copyable {
  public typealias End = CPU.End

  /// Forward the explicit terminal cause exactly as the base withdrawal is
  /// forwarded. The handle remains a reference to one pinned scheduler state:
  /// copying it cannot duplicate either the receiver token or the end record
  /// the underlying scheduler writes.
  @_semantics("tarwin.context.any")
  public mutating func withdraw(_ wait: Receiver, now: UInt64, end: End) -> Bool {
    unsafe state.pointee.withdraw(wait, now: now, end: end)
  }

  /// Forward donation revocation with its exact terminal cause. As with the
  /// base operation, the token is consumed by the pinned scheduler state or
  /// the answer is false; the handle adds no second revocation path.
  @_semantics("tarwin.context.any")
  public mutating func revoke(_ loan: Donation, now: UInt64, end: End) -> Bool {
    unsafe state.pointee.revoke(loan, now: now, end: end)
  }
}
