import Synchronization
import TarwinTime
import TarwinTimeDeep

/// Coalesced posting state for deadline republication across a lock
/// boundary.
///
/// IPC's deadline-change hooks are invoked with handle-table, channel, port
/// or timer-shard locks held, so they cannot enter a deep timer lane or
/// program an architectural comparator. They also do not need to carry the
/// deadline value across that boundary: the owning space's atomic earliest
/// deadline is already the authoritative publication. The hook therefore
/// only posts this signal. The worker that owns the lane claims it with
/// `begin`, republishes from that space, and finishes with `finish`; a post
/// that arrives while the worker runs is never lost.
///
/// The result of `post` is true exactly for the transition that makes the
/// signal posted from idle. The machine schedules its serialized lane worker
/// then. Posts made while one is posted or running are coalesced: one more
/// authoritative read of the space subsumes every earlier value.
@safe
public struct KernelDeadlineSignal: ~Copyable, Sendable {
  // 0: idle; 1: posted; 2: a worker owns the posted state; 3: as 2, with
  // another post coalesced behind it.
  private let state = Atomic<UInt64>(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Post another deadline-window change. True means the machine must
  /// schedule its lane worker; false means that worker or an existing post
  /// already carries the change. The deadline argument of the machine hook
  /// is deliberately not stored: the call space remains the source of truth,
  /// so a stale earlier value cannot survive cancellation or expiration.
  // Invariant: lock-free and bounded by contention alone; callable under
  // handle-table and channel locks and from interrupt context.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func post() -> Bool {
    while true {
      let current = state.load(ordering: .sequentiallyConsistent)
      switch current {
      case 0:
        if state.compareExchange(
          expected: 0, desired: 1, ordering: .sequentiallyConsistent
        ).exchanged {
          return true
        }
      case 1, 3:
        return false
      case 2:
        if state.compareExchange(
          expected: 2, desired: 3, ordering: .sequentiallyConsistent
        ).exchanged {
          return false
        }
      default:
        preconditionFailure("corrupt kernel deadline signal")
      }
    }
  }

  /// Claim the posted state for the machine's one serialized lane worker.
  /// False means no post is outstanding or another worker already owns it.
  @_semantics("tarwin.context.any")
  public borrowing func begin() -> Bool {
    state.compareExchange(
      expected: 1, desired: 2, ordering: .sequentiallyConsistent
    ).exchanged
  }

  /// Whether a lane worker currently owns the posted state. CPU-offline
  /// migration must observe false after the old lane's worker has been
  /// drained: moving registration routing while a worker owns the signal
  /// would strand that ownership when the retired worker never calls
  /// `finish`, dropping every later post behind it. A post in state 1 is
  /// safe to carry across the move; only worker ownership is not.
  @_semantics("tarwin.context.any")
  public borrowing func workerOwned() -> Bool {
    let current = state.load(ordering: .sequentiallyConsistent)
    return current == 2 || current == 3
  }

  /// Finish one lane-worker publication. True means a post arrived while the
  /// worker ran and the machine must schedule the worker again; the signal
  /// is then already in the posted state. False returns it to idle.
  @_semantics("tarwin.context.any")
  public borrowing func finish() -> Bool {
    while true {
      let current = state.load(ordering: .sequentiallyConsistent)
      switch current {
      case 2:
        if state.compareExchange(
          expected: 2, desired: 0, ordering: .sequentiallyConsistent
        ).exchanged {
          return false
        }
      case 3:
        if state.compareExchange(
          expected: 3, desired: 1, ordering: .sequentiallyConsistent
        ).exchanged {
          return true
        }
      default:
        preconditionFailure("kernel deadline publication finished without a worker")
      }
    }
  }
}

/// The posting state of the kernel-global asynchronous `Channel.call` heap.
public typealias KernelCallDeadlineSignal = KernelDeadlineSignal
/// The posting state of one kernel timer-object shard.
public typealias KernelTimerDeadlineSignal = KernelDeadlineSignal

/// The registration, hook posting and split-interrupt routing of the
/// kernel-global asynchronous `Channel.call` deadline heap in one deep lane.
///
/// Boot makes one router beside the lane that owns the heap's registration,
/// with a stable nonzero diagnostic token distinct from every other source
/// token in that lane. A machine implements `callDeadlineChanged` as
/// `router.deadlineChanged()`: that hook can be raised with handle-table and
/// channel locks held, so it only posts the router's coalesced signal. True
/// is the exact transition on which the machine schedules the lane worker;
/// the worker calls `programFromPost`. When a lane begin pass identifies
/// this registration as its pre-drain root, the interrupt owner calls
/// `drainComparatorDeadline` before `finishComparatorInterrupt`.
///
/// The router adds no call state of its own. It keeps the source/signal
/// pairing together so a due foreign center key cannot be routed into call
/// expiration and a lane worker cannot publish a signal for a different
/// registration. CPU offline moves the registration through the router's
/// `moveToLane`; its posting signal survives because it carries no lane or
/// deadline state.
@safe
public struct KernelCallDeadlineRouter: ~Copyable, @unchecked Sendable {
  /// The asynchronous-call heap's deadline-center registration in its
  /// current owning lane. CPU-offline migration replaces it through
  /// `moveToLane` alone.
  public private(set) var source: DeepDeadlineKey
  /// The stable diagnostic token every registration of this heap uses.
  public let token: UInt64
  private let signal = KernelCallDeadlineSignal()

  /// Register the asynchronous-call heap in `lane`. Nil means the token is
  /// zero or the lane cannot take another source.
  // Invariant: the caller uses the returned value only under the lane's
  // deadline serialization and keeps it for no longer than the registration.
  @_semantics("tarwin.context.any")
  public init?(lane: inout DeepTimerLane, token: UInt64) {
    guard token != 0, let source = registerKernelCallDeadlineSource(lane: &lane, token: token)
    else { return nil }
    self.source = source
    self.token = token
  }

  /// Move the heap's registration between lanes during a CPU-offline
  /// rendezvous, exactly `moveKernelCallDeadlineSource` with the router's
  /// token. True replaces the router's key with the destination
  /// registration; false leaves the old registration and this key intact.
  /// The double publication of the underlying move is what carries a call
  /// that races the rendezvous into the destination center.
  // Invariant: as `moveKernelCallDeadlineSource`; the rendezvous also
  // retires every lane worker and updates the machine's posting routing
  // before the old CPU stops servicing asynchronous-call posts.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func moveToLane(
    fromLane: inout DeepTimerLane, toLane: inout DeepTimerLane,
    calls: UnsafePointer<KernelCallSpace>
  ) -> Bool {
    // The rendezvous must first drain the old lane worker. Moving with a
    // claimed signal would strand its ownership when that worker never
    // finishes on the retired lane; a still-posted but unclaimed signal is
    // carried safely and republishes the destination's authoritative head.
    guard !signal.workerOwned(),
      let destination = unsafe moveKernelCallDeadlineSource(
        fromLane: &fromLane, source: source, toLane: &toLane, token: token,
        calls: calls)
    else { return false }
    source = destination
    return true
  }

  /// The machine hook for a possibly earlier asynchronous-call deadline.
  /// The deadline value is deliberately not stored: the call heap's atomic
  /// head is authoritative, so cancellation, answer or a still earlier call
  /// cannot be overwritten by stale hook data. True means the machine must
  /// schedule this lane's serialized worker.
  // Invariant: lock-free and bounded by contention alone; callable under
  // handle-table and channel locks and from interrupt context.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func deadlineChanged() -> Bool {
    signal.post()
  }

  /// Run this router's claimed lane-worker publication when its signal was
  /// posted. Nil means no post is outstanding.
  // Invariant: as `programKernelCallDeadlineFromPost`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func programFromPost<Hardware: DeepDeadlineTimerHardware>(
    lane: inout DeepTimerLane, calls: UnsafePointer<KernelCallSpace>,
    clock: SystemClocks, hardware: inout Hardware
  ) -> KernelCallDeadlinePublicationPass? {
    unsafe programKernelCallDeadlineFromPost(
      signal: signal, lane: &lane, source: source, calls: calls,
      clock: clock, hardware: &hardware)
  }

  /// Drain this router's asynchronous-call source when the lane begin pass's
  /// pre-drain root is its due registration. The result is nil when the root
  /// belongs to another subsystem or is not due; the router deliberately
  /// does not scan other sources because the center root is the bounded
  /// interrupt's dispatch evidence. Otherwise this is exactly
  /// `drainKernelCallDeadline`, including bounded exact-once expiration and
  /// post-drain republication before the lane finish pass's one comparator
  /// write.
  // Invariant: as `drainKernelCallDeadline`; the caller holds the lane
  // serialization from the begin pass until the finish pass.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func drainComparatorDeadline<M: PortCallMachine>(
    lane: inout DeepTimerLane, batch: DeepTimerInterruptBatch,
    machine: M, routing: KernelCallRouting, limit: Int = 64
  ) -> KernelCallDeadlineDrain? {
    guard kernelCallDeadlineSourceDue(batch: batch, source: source) else { return nil }
    return drainKernelCallDeadline(
      lane: &lane, source: source, batch: batch, machine: machine,
      routing: routing, limit: limit)
  }
}

/// The asynchronous-call deadline heap as one Monotonic deep-center source.
/// `.max`, the call space's empty value, withdraws the source; every other
/// value is already the coalesced earliest window end. The publication never
/// needs `unavailable`: the heap's atomic head is always readable evidence.
@_semantics("tarwin.context.any")
public func kernelCallDeepDeadlinePublication(_ deadline: UInt64) -> DeepDeadlinePublication {
  deadline == .max ? .none : .windowEnd(deadline)
}

/// Register the kernel's one asynchronous `Channel.call` deadline source in
/// a deep per-CPU lane. Asynchronous-call deadlines are Monotonic by Tarwin
/// §16.5; registering them on Boot would reinterpret the same instant on a
/// clock that can be corrected and that stops in sleep. The token is the
/// composition's stable diagnostic identity of this source.
///
/// The heap itself is kernel-global, so a composition registers it in exactly
/// one lane at a time. CPU-offline composition moves that registration under
/// the offline rendezvous before the old lane stops servicing interrupts;
/// duplicate long-lived registrations would make several CPUs race the same
/// deadlines. The call table's exact-once locking makes such a race safe but
/// needlessly duplicates interrupt work.
@_semantics("tarwin.context.any")
public func registerKernelCallDeadlineSource(
  lane: inout DeepTimerLane, token: UInt64
) -> DeepDeadlineKey? {
  lane.registerDeadlineSource(token: token, domain: .monotonic)
}

/// Move the kernel-global asynchronous-call deadline source between two deep
/// lanes during a CPU-offline rendezvous. The destination is registered and
/// given the heap's current authoritative head before the source registration
/// is withdrawn, and once more after it, so no live call deadline has a
/// missing center publication in the rendezvous even when an arming races
/// the move. A brief duplicate publication is deliberate and safe: the
/// call heap itself ends every call exactly once. No comparator is written
/// here; both lanes are serialized by the offline transition, whose ordinary
/// rendezvous replanning establishes the final hardware state.
///
/// Nil means either the old key was not the live Monotonic registration, the
/// destination lane had no source slot, or the move could not be completed.
/// Failure rolls the destination registration back where it had been made,
/// so a failed offline attempt cannot leave two lanes publishing the global
/// heap indefinitely.
// Invariant: both lanes are serialized by the CPU-offline rendezvous, and
// `calls` is the same pinned kernel-global call space both registrations
// describe.
@_semantics("tarwin.context.any")
@discardableResult
public func moveKernelCallDeadlineSource(
  fromLane: inout DeepTimerLane, source: DeepDeadlineKey,
  toLane: inout DeepTimerLane, token: UInt64,
  calls: UnsafePointer<KernelCallSpace>
) -> DeepDeadlineKey? {
  guard fromLane.deadlineSourceDomain(source) == .monotonic else { return nil }
  guard let destination = registerKernelCallDeadlineSource(lane: &toLane, token: token)
  else { return nil }
  guard unsafe publishKernelCallDeadline(lane: &toLane, source: destination, calls: calls) else {
    _ = toLane.unregisterDeadlineSource(destination)
    return nil
  }
  guard fromLane.unregisterDeadlineSource(source) else {
    _ = toLane.publishDeadlineSource(destination, publication: .none)
    _ = toLane.unregisterDeadlineSource(destination)
    return nil
  }
  // A new call can race the registration move from another CPU even though
  // both lanes themselves are rendezvous-serialized. Publish once more after
  // the old key is gone: a change made before this point is in the
  // destination center even when the worker its hook posted can no longer
  // publish the retired old key. A change made after it is carried by the
  // composition's post-move worker routing, which the offline rendezvous
  // establishes with this move.
  _ = unsafe publishKernelCallDeadline(lane: &toLane, source: destination, calls: calls)
  return destination
}

/// Publish the current earliest asynchronous-call deadline without touching
/// the architectural comparator. This is the form used in the middle of a
/// split comparator interrupt, after expiring the due calls and before the
/// interrupt owner makes one final comparator program from the whole center.
/// False means `source` is not the live registration or is registered on the
/// wrong clock.
// Invariant: called under the lane serialization; `calls` is the pinned
// kernel call space joined to the completion ports.
@_semantics("tarwin.context.any")
@discardableResult
public func publishKernelCallDeadline(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  calls: UnsafePointer<KernelCallSpace>
) -> Bool {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return false }
  let deadline = unsafe calls.pointee.nextDeadline
  return lane.publishDeadlineSource(
    source, publication: kernelCallDeepDeadlinePublication(deadline))
}

/// One claimed deadline-publication worker pass. `again` is the exact
/// rescheduling evidence of `KernelCallDeadlineSignal.finish`: true means a
/// hook posted while this pass ran and the machine must schedule the worker
/// once more. `mutation` and `comparator` are the deep lane's own results.
public struct KernelCallDeadlinePublicationPass: Equatable, Sendable {
  public let mutation: Bool
  public let comparator: DeepTicklessUpdate?
  public let again: Bool

  @_semantics("tarwin.context.any")
  public init(mutation: Bool, comparator: DeepTicklessUpdate?, again: Bool) {
    self.mutation = mutation
    self.comparator = comparator
    self.again = again
  }
}

/// Run the machine's one serialized lane-worker pass for a posted
/// asynchronous-call deadline change. Nil means no post was outstanding (or
/// another worker claimed it first), so the machine must not touch the lane
/// for this signal. Otherwise the call space's authoritative current head is
/// published and the comparator replanned exactly once, even if the hook's
/// original deadline was meanwhile cancelled, answered or superseded.
// Invariant: as `programKernelCallDeadline`; `signal` is pinned initialized
// storage shared by the machine hook and this worker.
@_semantics("tarwin.context.any")
@discardableResult
public func programKernelCallDeadlineFromPost<Hardware: DeepDeadlineTimerHardware>(
  signal: borrowing KernelCallDeadlineSignal,
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  calls: UnsafePointer<KernelCallSpace>, clock: SystemClocks,
  hardware: inout Hardware
) -> KernelCallDeadlinePublicationPass? {
  guard signal.begin() else { return nil }
  let result = unsafe programKernelCallDeadline(
    lane: &lane, source: source, calls: calls, clock: clock, hardware: &hardware)
  let again = signal.finish()
  return KernelCallDeadlinePublicationPass(
    mutation: result?.mutation ?? false, comparator: result?.comparator ?? nil, again: again)
}

/// Publish the current earliest asynchronous-call deadline and replan the
/// owning CPU's architectural comparator in the same serialized operation.
/// This is the normal lane-worker operation after `KernelCallDeadlineSignal`
/// reports that a new earliest call was taken on. The result is the deep
/// lane's exact mutation/comparator state, or nil when `source` is not a
/// live Monotonic registration.
// Invariant: called on the lane's owning CPU under its serialization;
// `hardware` is that lane's comparator and `calls` is pinned kernel storage.
@_semantics("tarwin.context.any")
@discardableResult
public func programKernelCallDeadline<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  calls: UnsafePointer<KernelCallSpace>, clock: SystemClocks,
  hardware: inout Hardware
) -> DeepTimerReplanResult<Bool>? {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return nil }
  let deadline = unsafe calls.pointee.nextDeadline
  return lane.publishDeadlineSourceAndReplan(
    source,
    publication: kernelCallDeepDeadlinePublication(deadline),
    clock: clock, hardware: &hardware)
}

/// Whether the pre-drain comparator-interrupt root is both this asynchronous
/// call source and already due. As with other external center sources, a call
/// due behind another owner's root is deliberately left for the next bounded
/// pass after that owner drains; one interrupt window does not grow with the
/// number of deadline-owning subsystems.
@_semantics("tarwin.context.any")
public func kernelCallDeadlineSourceDue(
  batch: DeepTimerInterruptBatch, source: DeepDeadlineKey
) -> Bool {
  guard let deadline = batch.deadline else { return false }
  return deadline.source == source && deadline.due
}

/// The bounded asynchronous-call work of one split comparator interrupt.
/// `expired` is the number of calls completed as Timeout; `republished` is
/// whether the source's post-drain earliest window was written back to the
/// center. Both are zero/false when the pre-drain root was not this due
/// source. Nil means `source` is not a live Monotonic registration and the
/// composition must not route interrupt work through it.
public struct KernelCallDeadlineDrain: Equatable, Sendable {
  public let expired: Int
  public let republished: Bool

  @_semantics("tarwin.context.any")
  public init(expired: Int, republished: Bool) {
    self.expired = expired
    self.republished = republished
  }
}

/// Drain at most `limit` due asynchronous calls for this comparator source
/// and republish the heap's post-drain earliest deadline, without writing
/// the architectural comparator. The interrupt owner calls this only when
/// `kernelCallDeadlineSourceDue` is true, then finishes the split interrupt
/// once so every implicated owner shares one final comparator program.
///
/// The completion work itself is bounded by `limit` and uses the
/// kernel-global `expireKernelCalls`, so it needs no calling process, channel
/// context or user-memory access. If `limit` is reached the republished
/// deadline is still due and the final replan produces another immediate
/// pass rather than dropping the backlog.
// Invariant: `lane`, `batch` and `source` belong to one serialized split
// comparator interrupt; `machine` is the interrupt owner's machine and
// `routing` names pinned kernel spaces. No handle-table, channel or port
// lock is held.
@_semantics("tarwin.context.any")
@discardableResult
public func drainKernelCallDeadline<M: PortCallMachine>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  batch: DeepTimerInterruptBatch,
  machine: M, routing: KernelCallRouting, limit: Int = 64
) -> KernelCallDeadlineDrain? {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return nil }
  guard kernelCallDeadlineSourceDue(batch: batch, source: source) else {
    return KernelCallDeadlineDrain(expired: 0, republished: false)
  }
  let expired = expireKernelCalls(routing, machine: machine, limit: limit)
  let republished = unsafe publishKernelCallDeadline(
    lane: &lane, source: source, calls: routing.calls)
  return KernelCallDeadlineDrain(expired: expired, republished: republished)
}
