import TarwinIPCKernel

/// The coalesced wake edge between arbitrary port-ring release contexts and
/// the one memory worker that drains a `MemoryPortRings` value.
///
/// Releasing a ring pin is an any-context operation: it can run under object,
/// handle-table, port or scheduler locks. It therefore cannot enter the
/// memory manager. The release first publishes the pin on `PortRingPins`'s
/// atomic release list and then reaches this endpoint. `post` coalesces
/// concurrent releases without losing one: the first release not already
/// represented by the worker invokes the composition's worker-wake operation,
/// while later releases are carried by the same posted state or by the state
/// of a worker already running.
///
/// The endpoint is pinned kernel storage. Its wake operation may run in the
/// release context, so it must be the ordinary scheduler wake of the memory
/// worker and nothing more: no memory-manager work, no sleeping and no lock
/// acquisition that object destruction may not already take. The composition
/// passes the endpoint's address as the wake context of
/// `KernelMemoryPortRingGate`, with `portRingDrainWakePosted` as the wake
/// operation, then gives the same endpoint to `MemoryPortRingDrainWorker`.
@safe
public struct PortRingDrainWake: ~Copyable, @unchecked Sendable {
  public typealias WakeWorker = @convention(c) (UnsafeRawPointer?) -> Void

  /// The same split-state publication discipline as the IPC deadline lane
  /// workers: idle, posted, worker-owned, or worker-owned with another post
  /// coalesced behind it. The pin table remains the source of truth; no pin
  /// identity or release count is duplicated here.
  private let signal = KernelDeadlineSignal()
  private let wakeContext: UnsafeRawPointer?
  private let wakeOperation: WakeWorker

  /// `wake` is the memory worker's scheduler wake and `context` is the word
  /// it expects. Both must stay valid for as long as any release can reach
  /// this endpoint.
  // Invariant: the caller's pinning promise is taken once; the context is
  // stored and passed back, never interpreted here.
  @_semantics("tarwin.context.any")
  public init(context: UnsafeRawPointer?, wake: WakeWorker) {
    unsafe self.wakeContext = context
    unsafe self.wakeOperation = wake
  }

  /// Represent another released pin. The first unrepresented post invokes
  /// the composition's worker wake and answers true. False means the post is
  /// already represented by an outstanding wake or by the running worker.
  // Invariant: lock-free and bounded by contention alone; callable in any
  // object-destruction or interrupt context. The release list publication
  // happened before the caller reached this endpoint, so a worker that
  // finished before this post cannot miss the release.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func post() -> Bool {
    guard signal.post() else { return false }
    unsafe wakeOperation(wakeContext)
    return true
  }

  /// Claim the posted state for the memory worker. False means there is no
  /// outstanding post or another worker already owns it.
  // Invariant: exactly one memory worker calls this serialization edge.
  @_semantics("tarwin.context.any")
  borrowing func begin() -> Bool { signal.begin() }

  /// Finish one bounded worker turn. True means a release was posted while
  /// the turn ran and the worker must run another turn; the endpoint is then
  /// already in the posted state. False returns it to idle.
  // Invariant: called only by the worker that successfully claimed `begin`.
  @_semantics("tarwin.context.any")
  borrowing func finish() -> Bool { signal.finish() }

  /// Represent still-pending drain work to the worker that just finished.
  /// This deliberately does not invoke the scheduler wake: the running worker
  /// receives the repost synchronously in its turn result and is contractually
  /// responsible for the next turn. A release racing the repost either already
  /// posted the endpoint or does so through the ordinary waking `post`.
  // Invariant: called immediately after `finish` observed idle, with the
  // released-pin list still nonempty.
  @_semantics("tarwin.context.any")
  borrowing func repostForPendingWork() {
    _ = signal.post()
  }
}

/// The `KernelMemoryPortRingGate` wake operation for a pinned
/// `PortRingDrainWake`. The context is the endpoint's address. This function
/// intentionally performs no memory work: it only coalesces the release and,
/// when the release is not already represented, invokes the scheduler wake
/// stored in the endpoint.
// Invariant: `context` is the pinned endpoint the composition passed to the
// gate. It is only converted back to the type the composition created.
@_semantics("tarwin.context.any")
public func portRingDrainWakePosted(_ context: UnsafeRawPointer?) {
  guard let context = unsafe context else {
    preconditionFailure("port-ring drain wake without its endpoint")
  }
  unsafe context.assumingMemoryBound(to: PortRingDrainWake.self).pointee.post()
}

/// Exact evidence of one claimed memory-worker turn. `drain` is the bounded
/// pin-table pass itself. `reposted` means release traffic arrived while that
/// pass ran or its bounded backlog remained undrained. The endpoint is
/// already posted again and no second scheduler wake was generated for that
/// state, so the worker must run or explicitly schedule another turn before
/// it can sleep.
public struct MemoryPortRingDrainTurn: Equatable, Sendable {
  public let drain: PortRingDrainPass
  public let reposted: Bool

  @_semantics("tarwin.context.any")
  public init(drain: PortRingDrainPass, reposted: Bool) {
    self.drain = drain
    self.reposted = reposted
  }
}

/// The bounded worker half of a `MemoryPortRings` composition.
///
/// The worker value itself is only a copyable arrangement of the ring-memory
/// veneer and the pinned wake endpoint. The composition gives it to exactly
/// one memory worker lane; copies are routing conveniences, not independent
/// workers. A kernel memory worker calls `turn` when its scheduler wake
/// fires. Nil means no post is outstanding, as can happen when a wake that
/// was already queued is overtaken by the worker's own reposted turns;
/// otherwise the turn performs exactly one bounded `drainPass` and reports
/// whether release traffic or a still-pending backlog has already posted the
/// endpoint again. A composition that cannot loop immediately must explicitly
/// schedule its worker for every true `reposted` answer before that worker
/// can sleep; the endpoint does not wake it a second time for the same post.
///
/// Budgets must be positive. A zero budget cannot make progress, and
/// consuming the posted state for it would leave released pins pending with
/// no later wake. The composition therefore gives its worker a nonzero
/// bounded quantum. Repeating turns while `reposted` is worker scheduling,
/// not an unbounded serialized drain: every turn has fresh pin and page
/// budgets and every batch re-enters the memory serialization.
@safe
public struct MemoryPortRingDrainWorker<Gate: PortRingMemoryGate> {
  public let rings: MemoryPortRings<Gate>
  public let wake: UnsafePointer<PortRingDrainWake>

  /// `wake` is pinned endpoint storage that outlives every worker copy. It
  /// must be the same endpoint the rings' gate posts to, or releases and
  /// worker passes would use different coalescing states.
  // Invariant: the caller's pinning and same-endpoint promises are taken
  // once; the endpoint is only dereferenced through its own atomic state.
  @_semantics("tarwin.context.any")
  public init(rings: MemoryPortRings<Gate>, wake: UnsafePointer<PortRingDrainWake>) {
    self.rings = rings
    unsafe self.wake = wake
  }

  /// Run one bounded worker turn after a wake. Both budgets must be
  /// positive; see the type contract. The turn claims the endpoint before
  /// entering the memory serialization, so a release published during the
  /// drain is represented in the endpoint even when the pass's pin budget is
  /// already spent.
  // Invariant: `wake` is the pinned endpoint the initializer was promised.
  // `finish` is called exactly once for a successful `begin`, preserving the
  // endpoint's single-worker ownership invariant.
  @_semantics("tarwin.context.sleepable")
  public borrowing func turn(pinBudget: Int, pageBudget: Int = .max) -> MemoryPortRingDrainTurn? {
    precondition(pinBudget > 0, "a memory-worker turn needs a positive pin budget")
    precondition(pageBudget > 0, "a memory-worker turn needs a positive page budget")
    let wake = unsafe self.wake
    guard unsafe wake.pointee.begin() else { return nil }
    let drain = rings.drainPass(pinBudget: pinBudget, pageBudget: pageBudget)
    var reposted = unsafe wake.pointee.finish()
    if drain.pending, !reposted {
      // Every release of the still-pending backlog may have been posted before
      // this turn claimed the endpoint. Their posts are now consumed, so the
      // backlog itself must keep the endpoint posted; otherwise a bounded
      // quantum would retire the only wake that can ever drain the remainder.
      // A release racing this re-post either finds the endpoint posted or
      // posts it first, and in both cases the same posted state represents
      // both kinds of work.
      unsafe wake.pointee.repostForPendingWork()
      reposted = true
    }
    return MemoryPortRingDrainTurn(drain: drain, reposted: reposted)
  }
}
