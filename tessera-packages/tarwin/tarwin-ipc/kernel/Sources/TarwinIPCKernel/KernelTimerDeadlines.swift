import Synchronization
import TarwinTime
import TarwinTimeDeep

/// One timer-object shard as a Monotonic deep-center source.
///
/// `KernelTimerSpace.nextDeadline(shard:)` is a Monotonic instant even for
/// timers armed on the Boot clock: the table converts Boot deadlines with
/// the accumulated sleep offset and recomputes that offset when the system
/// wakes. Every shard is therefore one `.monotonic` source, independent of
/// the clocks of its member timers. `.max`/nil withdraws the source; every
/// other value is already the shard's coalesced earliest window end. The
/// publication never needs `unavailable`: the shard head is atomic readable
/// evidence.
///
/// `KernelTimerSpace.systemSlept(for:)` deliberately raises no per-shard
/// `timerDeadlineChanged` hook: resume happens outside ordinary call and
/// ring-turn serialization and every shard can change at once. The resume
/// composition must republish or replan every live shard source through the
/// operations in this file before relying on its lane again; otherwise a
/// Boot deadline reached in sleep could remain hidden behind the pre-sleep
/// Monotonic publication.
@_semantics("tarwin.context.any")
public func kernelTimerDeepDeadlinePublication(_ deadline: UInt64?) -> DeepDeadlinePublication {
  if let deadline { return .windowEnd(deadline) }
  return .none
}

/// The per-shard posting state a kernel machine uses to implement
/// `TimerCallMachine.timerDeadlineChanged` without entering a deep timer
/// lane under caller locks.
///
/// The composition allocates one signal slot for each timer shard, pins that
/// storage for the life of the kernel, and implements its machine hook as
/// `posts.post(shard:)`. True is the exact
/// transition on which it schedules the owning CPU's serialized lane worker;
/// false is already covered by an outstanding post or running worker, or
/// names no shard. The worker then calls `programFromPost` for the same
/// shard. The deadline argument of the hook is deliberately not
/// stored: the shard's atomic head is authoritative, so cancellation or a
/// still earlier arming cannot be overwritten by stale hook data.
@safe
public struct KernelTimerDeadlinePosts: ~Copyable, @unchecked Sendable {
  private let signals: ChannelSlab<KernelTimerDeadlineSignal>

  /// The number of shard signals, equal to the timer space's shard count in
  /// a correct composition.
  public var count: Int { signals.count }

  /// `storage` is pinned and reached only through this value until the
  /// kernel's timer space is gone. It may be uninitialized; every element is
  /// initialized here, as the fixed object spaces do for their slabs. The
  /// count must be exactly the pinned timer space's shard count: a missing
  /// signal would drop a hook, and an extra one would let a machine route a
  /// shard no lane can drain.
  // Invariant: the caller's promise above, taken once; `timers` is the
  // pinned kernel timer space the signals describe.
  @_semantics("tarwin.context.any")
  public init?(
    storage: UnsafeMutableBufferPointer<KernelTimerDeadlineSignal>,
    timers: UnsafePointer<KernelTimerSpace>
  ) {
    let shardCount = unsafe timers.pointee.shardCount
    guard let signals = unsafe ChannelSlab(storage), signals.count == shardCount else { return nil }
    self.signals = signals
    for shard in 0..<signals.count { signals.initialize(shard, to: KernelTimerDeadlineSignal()) }
  }

  /// Post a deadline-window change of `shard`. True means the machine must
  /// schedule that shard owner's serialized lane worker; false means the
  /// change is already carried or the shard does not exist. This is bounded
  /// lock-free work and is safe under the handle-table, channel and port
  /// locks from which timer hooks can be raised.
  // Invariant: the initializer's pinned-storage promise.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func post(shard: Int) -> Bool {
    guard shard >= 0, shard < signals.count else { return false }
    return signals[shard].post()
  }

  /// Whether a lane worker currently owns `shard`'s posted state. CPU
  /// offline must observe false after draining the old lane's worker before
  /// moving the shard registration; moving a claimed signal would strand its
  /// ownership when that retired worker never finishes. False for a shard
  /// outside the table as well, although such a shard cannot migrate.
  // Invariant: the initializer's pinned-storage promise.
  @_semantics("tarwin.context.any")
  public borrowing func workerOwned(shard: Int) -> Bool {
    guard shard >= 0, shard < signals.count else { return false }
    return signals[shard].workerOwned()
  }

  /// Run the serialized lane-worker publication pass of `shard` when its
  /// signal was posted. Nil means there was no outstanding post or the shard
  /// does not exist; in both cases the worker must not touch the lane for
  /// this signal. All deadline and comparator behavior is exactly
  /// `programKernelTimerDeadlineFromPost`.
  // Invariant: as `programKernelTimerDeadlineFromPost`, with this value's
  // pinned signal storage.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func programFromPost<Hardware: DeepDeadlineTimerHardware>(
    shard: Int, lane: inout DeepTimerLane, source: DeepDeadlineKey,
    timers: UnsafePointer<KernelTimerSpace>, clock: SystemClocks,
    hardware: inout Hardware
  ) -> KernelTimerDeadlinePublicationPass? {
    guard shard >= 0, shard < signals.count else { return nil }
    return unsafe programKernelTimerDeadlineFromPost(
      signal: signals[shard], lane: &lane, source: source, timers: timers,
      shard: shard, clock: clock, hardware: &hardware)
  }
}

/// What a timer-shard deadline hook did to the lane-worker scheduler.
/// `.carried` means the change is already represented by an outstanding post
/// or running worker, so scheduling nothing is exact rather than loss.
public enum KernelTimerDeadlineHookPost: Equatable, Sendable {
  /// The post newly appeared and this CPU owns the shard now; schedule its
  /// serialized lane worker.
  case schedule(cpu: UInt32)
  /// The shard's signal was already posted or owned by a worker.
  case carried
  /// The post newly appeared but the composition has not assigned the shard
  /// to an online lane. The assignment or migration path must schedule the
  /// destination worker once when it installs an owner; migration does so
  /// unconditionally, as documented on the assignment table.
  case noOwner
  /// The shard is outside the pinned timer space.
  case invalid
}

/// The machine's fixed shard-to-lane assignment table for timer deadline
/// posts. `KernelTimerDeadlinePosts` knows only signal coalescing; this table
/// is the other half a machine hook needs in order to choose the CPU whose
/// serialized deep-timer lane worker must run. It deliberately contains no
/// source keys: registration ownership stays in routers, while this atomic
/// routing evidence can be read under caller locks after `post` succeeds.
///
/// Entries begin unassigned. Boot assigns each shard when it registers that
/// shard's router in the initial lane. CPU offline replaces an entry only
/// after the rendezvous has successfully moved the registration, then
/// schedules the destination lane worker once even if no hook answered
/// `.schedule` for it. That unconditional bounded kick is part of the
/// migration protocol: a post can cross the window in which hooks still read
/// the retired owner, and the destination worker's authoritative shard read
/// subsumes it. The registration move's double publication covers arming
/// already present at the move; later posts are either routed to the new
/// owner or carried by that kick.
@safe
public struct KernelTimerDeadlineLaneAssignments: ~Copyable, @unchecked Sendable {
  private let owners: ChannelSlab<Atomic<UInt32>>

  /// The number of shard entries, exactly the timer space's shard count in a
  /// valid composition.
  public var count: Int { owners.count }

  /// `storage` is pinned and reached only through this value until the
  /// kernel's timer space is gone. It may be uninitialized; every element is
  /// initialized here to the unassigned owner. The count must exactly match
  /// the pinned timer space's shard count.
  // Invariant: the caller's promise above, taken once; `timers` is the pinned
  // kernel timer space the entries describe.
  @_semantics("tarwin.context.any")
  public init?(
    storage: UnsafeMutableBufferPointer<Atomic<UInt32>>,
    timers: UnsafePointer<KernelTimerSpace>
  ) {
    let shardCount = unsafe timers.pointee.shardCount
    guard let owners = unsafe ChannelSlab(storage), owners.count == shardCount else { return nil }
    self.owners = owners
    for index in 0..<owners.count {
      owners.initialize(index, to: Atomic<UInt32>(.max))
    }
  }

  /// The online CPU currently assigned to `shard`, nil when the shard is
  /// invalid or has no lane owner. The answer is routing evidence at one
  /// atomic instant; the posting protocol above is what makes migration safe.
  // Invariant: the initializer's pinned-storage promise.
  @_semantics("tarwin.context.any")
  public borrowing func owner(of shard: Int) -> UInt32? {
    guard shard >= 0, shard < owners.count else { return nil }
    let cpu = owners[shard].load(ordering: .acquiring)
    guard cpu != .max else { return nil }
    return cpu
  }

  /// Assign `shard` to `cpu`, or make it unassigned when `cpu` is nil.
  /// Registration movement itself belongs to `KernelTimerDeadlineRouter`;
  /// this store is only worker routing. During CPU-offline migration the
  /// replacement owner is stored only after `moveToLane` has succeeded, so a
  /// hook that reads the destination cannot reach a lane before the
  /// registration exists there; the rendezvous then schedules the destination
  /// worker once whether or not a concurrent hook routed there. False means
  /// the shard is outside the table or the CPU is `UInt32.max`, the fixed
  /// unassigned sentinel.
  // Invariant: the caller serializes assignment changes with the lane
  // registration move they describe. Hook readers are atomic and never mutate.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func assign(shard: Int, cpu: UInt32?) -> Bool {
    guard shard >= 0, shard < owners.count else { return false }
    if let cpu {
      guard cpu != .max else { return false }
      owners[shard].store(cpu, ordering: .releasing)
    } else {
      owners[shard].store(.max, ordering: .releasing)
    }
    return true
  }

  /// The complete machine-hook half of a deadline change: coalesce the post
  /// and, only when this is the newly appearing post, answer which lane owner
  /// must be scheduled. The machine performs no scan, stores no stale
  /// deadline value and never invokes a lane under the caller locks that
  /// raised the hook.
  // Invariant: `posts` is the pinned posting table for the same timer space.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func postForHook(
    shard: Int, posts: borrowing KernelTimerDeadlinePosts
  ) -> KernelTimerDeadlineHookPost {
    guard shard >= 0, shard < owners.count else { return .invalid }
    guard posts.post(shard: shard) else { return .carried }
    guard let cpu = owner(of: shard) else { return .noOwner }
    return .schedule(cpu: cpu)
  }
}

/// Copyable shard/source routing evidence for one timer-shard registration
/// currently assigned to a deep lane. Unlike the noncopyable router that owns
/// registration operations, this value is only a fixed-storage index record:
/// a composition may keep per-lane arrays of these records, rewrite them in a
/// CPU-offline rendezvous and scan them during system-resume republication.
/// A stale record cannot republish a moved registration because its key fails
/// the destination lane's live-registration check.
public struct KernelTimerDeadlineLaneSource: Equatable, Sendable {
  /// The timer-object shard whose atomic head is published.
  public let shard: Int
  /// The stable diagnostic token the registration must still carry.
  public let token: UInt64
  /// The shard's live registration in the lane this record is for.
  public let source: DeepDeadlineKey

  @_semantics("tarwin.context.any")
  public init(shard: Int, token: UInt64, source: DeepDeadlineKey) {
    self.shard = shard
    self.token = token
    self.source = source
  }
}

/// One timer shard's registration and split-interrupt routing in the deep
/// per-CPU lane that currently owns it. Boot makes one beside that lane,
/// with a stable nonzero diagnostic token distinct from every other source
/// token that can ever share the lane, including another shard moved there
/// by CPU offline. Machine hooks use the kernel-global
/// `KernelTimerDeadlinePosts` table because they can be raised under caller
/// locks; the lane worker then calls this router's `programFromPost`. When
/// the lane's begin pass identifies this registration as its pre-drain root,
/// the interrupt owner calls `drainComparatorDeadline` before
/// `finishComparatorInterrupt`.
///
/// The router adds no timer state of its own. It keeps the shard/source
/// pairing that a composition otherwise has to carry separately, so a due
/// foreign center key cannot be routed into timer-object work and one shard
/// cannot accidentally publish another shard's atomic head.
@safe
public struct KernelTimerDeadlineRouter: ~Copyable, @unchecked Sendable {
  /// The timer-object shard this router publishes and drains.
  public let shard: Int
  /// The shard's deadline-center registration in its current owning lane.
  /// CPU-offline migration replaces it through `moveToLane` alone.
  public private(set) var source: DeepDeadlineKey
  /// The stable diagnostic token every registration of this shard uses.
  public let token: UInt64

  /// Copyable routing evidence for fixed per-lane assignment storage. The
  /// value is a snapshot for the composition's serialized lane management;
  /// CPU-offline migration must replace it when `moveToLane` replaces `source`.
  @_semantics("tarwin.context.any")
  public var laneSource: KernelTimerDeadlineLaneSource {
    KernelTimerDeadlineLaneSource(shard: shard, token: token, source: source)
  }

  /// Register `shard` in `lane`. Nil means the token is zero, the shard is
  /// outside the pinned timer space, or the lane cannot take another source.
  // Invariant: the caller uses the returned value only under the lane's
  // deadline serialization and keeps it for no longer than the registration.
  @_semantics("tarwin.context.any")
  public init?(
    lane: inout DeepTimerLane, shard: Int, token: UInt64,
    timers: UnsafePointer<KernelTimerSpace>
  ) {
    let shardCount = unsafe timers.pointee.shardCount
    guard token != 0, shard >= 0, shard < shardCount,
      let source = registerKernelTimerDeadlineSource(lane: &lane, token: token)
    else { return nil }
    self.shard = shard
    self.source = source
    self.token = token
  }

  /// Move this shard's registration between lanes during a CPU-offline
  /// rendezvous, exactly `moveKernelTimerDeadlineSource` with the router's
  /// shard/token pair. `posts` is the composition's pinned posting table for
  /// the same timer space; the move refuses while a lane worker owns this
  /// shard's post. True replaces the router's key with the destination
  /// registration; false leaves the old registration and this key intact.
  /// The double publication of the underlying move is what carries an arming
  /// that races the rendezvous into the destination center.
  // Invariant: as `moveKernelTimerDeadlineSource`; the rendezvous also
  // retires every lane worker and updates the machine's shard-to-CPU posting
  // routing before the old CPU stops servicing timer posts.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func moveToLane(
    fromLane: inout DeepTimerLane, toLane: inout DeepTimerLane,
    posts: borrowing KernelTimerDeadlinePosts,
    timers: UnsafePointer<KernelTimerSpace>
  ) -> Bool {
    // The rendezvous must first drain the old lane worker. Moving with a
    // claimed signal would strand its ownership when that worker never
    // finishes on the retired lane; a still-posted but unclaimed signal is
    // carried safely and republishes the destination's authoritative head.
    guard !posts.workerOwned(shard: shard),
      let destination = unsafe moveKernelTimerDeadlineSource(
        fromLane: &fromLane, source: source, toLane: &toLane, token: token,
        timers: timers, shard: shard)
    else { return false }
    source = destination
    return true
  }

  /// Publish this shard's authoritative current head without touching the
  /// architectural comparator, exactly `publishKernelTimerDeadline` for the
  /// router's shard/source pair.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func publish(
    lane: inout DeepTimerLane, timers: UnsafePointer<KernelTimerSpace>
  ) -> Bool {
    unsafe publishKernelTimerDeadline(
      lane: &lane, source: source, timers: timers, shard: shard)
  }

  /// Publish this shard's authoritative current head and replan the owning
  /// lane's comparator in one serialized operation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func program<Hardware: DeepDeadlineTimerHardware>(
    lane: inout DeepTimerLane, timers: UnsafePointer<KernelTimerSpace>,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool>? {
    unsafe programKernelTimerDeadline(
      lane: &lane, source: source, timers: timers, shard: shard,
      clock: clock, hardware: &hardware)
  }

  /// Run this shard's claimed lane-worker publication from the composition's
  /// pinned posting table. Nil means no post is outstanding or the table has
  /// no such shard.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func programFromPost<Hardware: DeepDeadlineTimerHardware>(
    posts: borrowing KernelTimerDeadlinePosts,
    lane: inout DeepTimerLane, timers: UnsafePointer<KernelTimerSpace>,
    clock: SystemClocks, hardware: inout Hardware
  ) -> KernelTimerDeadlinePublicationPass? {
    unsafe posts.programFromPost(
      shard: shard, lane: &lane, source: source, timers: timers,
      clock: clock, hardware: &hardware)
  }

  /// Drain this router's shard when the lane begin pass's pre-drain root is
  /// its due registration. The result is nil when the root belongs to another
  /// subsystem or is not due; the router deliberately does not scan or drain
  /// unrelated shards because the center root is the bounded interrupt's
  /// dispatch evidence. Otherwise this is exactly
  /// `drainKernelTimerDeadline`, including its bounded firing and post-drain
  /// republication before the lane finish pass's one comparator write.
  // Invariant: as `drainKernelTimerDeadline`; the caller holds the lane
  // serialization from the begin pass until the finish pass.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func drainComparatorDeadline<M: TimerCallMachine>(
    lane: inout DeepTimerLane, batch: DeepTimerInterruptBatch,
    context: KernelTimerContext<M>, timers: UnsafePointer<KernelTimerSpace>,
    limit: Int = 64
  ) -> KernelTimerDeadlineDrain? {
    guard kernelTimerDeadlineSourceDue(batch: batch, source: source) else { return nil }
    return unsafe drainKernelTimerDeadline(
      lane: &lane, source: source, batch: batch, context: context,
      timers: timers, shard: shard, limit: limit)
  }
}

/// Register one timer-object shard in the deep timer lane of the CPU that
/// owns it. The token is the composition's stable diagnostic identity of the
/// shard. A composition registers exactly one center source for each shard;
/// while its CPU is online that source belongs to the same-indexed lane.
///
/// Timer deadlines do not move shards as a consequence of offline drain or
/// owner migration. CPU-offline composition instead moves this registration
/// with `moveKernelTimerDeadlineSource` under the offline rendezvous and any
/// online CPU may drain the now ownerless shard. Several lanes can then hold
/// several distinct shard sources, but no two lanes hold the same shard.
@_semantics("tarwin.context.any")
public func registerKernelTimerDeadlineSource(
  lane: inout DeepTimerLane, token: UInt64
) -> DeepDeadlineKey? {
  lane.registerDeadlineSource(token: token, domain: .monotonic)
}

/// Move one shard's timer deadline source between deep lanes during a
/// CPU-offline rendezvous. The destination is registered and given the
/// shard's current authoritative head before the old registration is
/// withdrawn, and once more after it, so no armed timer has a missing center
/// publication in the rendezvous even when an arming races the move. A brief
/// duplicate publication is deliberate and safe: firing is serialized by
/// the shard lock, and every armed operation is completed
/// exactly once by the timer table. No comparator is written here; the
/// offline transition's ordinary rendezvous replanning establishes the final
/// hardware state.
///
/// Nil means either the old key was not the live Monotonic registration, the
/// destination lane had no source slot, the shard is outside the pinned
/// timer space, or the move could not be completed. Failure rolls the
/// destination registration back where it had been made, so a failed offline
/// attempt cannot leave two lanes publishing one shard indefinitely.
// Invariant: both lanes are serialized by the CPU-offline rendezvous, and
// `timers` is pinned kernel storage valid for `shard`.
@_semantics("tarwin.context.any")
@discardableResult
public func moveKernelTimerDeadlineSource(
  fromLane: inout DeepTimerLane, source: DeepDeadlineKey,
  toLane: inout DeepTimerLane, token: UInt64,
  timers: UnsafePointer<KernelTimerSpace>, shard: Int
) -> DeepDeadlineKey? {
  let shardCount = unsafe timers.pointee.shardCount
  guard fromLane.deadlineSourceDomain(source) == .monotonic,
    shard >= 0, shard < shardCount
  else { return nil }
  guard let destination = registerKernelTimerDeadlineSource(lane: &toLane, token: token)
  else { return nil }
  guard unsafe publishKernelTimerDeadline(
    lane: &toLane, source: destination, timers: timers, shard: shard)
  else {
    _ = toLane.unregisterDeadlineSource(destination)
    return nil
  }
  guard fromLane.unregisterDeadlineSource(source) else {
    _ = toLane.publishDeadlineSource(destination, publication: .none)
    _ = toLane.unregisterDeadlineSource(destination)
    return nil
  }
  // A shard arming can race the registration move from another CPU even
  // though both lanes themselves are rendezvous-serialized. Publish once
  // more after the old key is gone: a change made before this point is in
  // the destination center even when the worker its hook posted can no
  // longer publish the retired old key. A change made after it is carried by
  // the composition's post-move worker routing, which the offline rendezvous
  // establishes with this move.
  _ = unsafe publishKernelTimerDeadline(
    lane: &toLane, source: destination, timers: timers, shard: shard)
  return destination
}

/// Publish one shard's current earliest programmed window without touching
/// the architectural comparator. This is the form used in the middle of a
/// split comparator interrupt, after bounded firing and before the interrupt
/// owner makes one final comparator program from the whole center. False
/// means `source` is not the live registration, is registered on the wrong
/// clock, or names a shard outside the timer space.
// Invariant: called under the lane serialization; `timers` is pinned kernel
// storage valid for `shard`.
@_semantics("tarwin.context.any")
@discardableResult
public func publishKernelTimerDeadline(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  timers: UnsafePointer<KernelTimerSpace>, shard: Int
) -> Bool {
  let shardCount = unsafe timers.pointee.shardCount
  guard lane.deadlineSourceDomain(source) == .monotonic,
    shard >= 0, shard < shardCount
  else { return false }
  let deadline = unsafe timers.pointee.nextDeadline(shard: shard)
  return lane.publishDeadlineSource(
    source, publication: kernelTimerDeepDeadlinePublication(deadline))
}

/// One claimed timer-shard deadline-publication worker pass. `again` is the
/// exact rescheduling evidence of `KernelTimerDeadlineSignal.finish`: true
/// means a hook posted while this pass ran and the machine must schedule the
/// worker once more. `mutation` and `comparator` are the deep lane's own
/// results.
public struct KernelTimerDeadlinePublicationPass: Equatable, Sendable {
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
/// timer-shard deadline change. Nil means no post was outstanding (or another
/// worker claimed it first), so the machine must not touch the lane for this
/// signal. Otherwise the shard's authoritative current head is published and
/// the comparator replanned exactly once.
///
/// `KernelTimerSpace` invokes its machine hook only when a deadline moves
/// earlier. That is sufficient rather than stale-prone: the worker reads the
/// shard's atomic head after every post, so cancellation or expiration that
/// happens before the pass is reflected exactly. If cancellation happens
/// after a pass, the already programmed earlier interrupt can fire
/// spuriously, but the bounded drain then republishes the later or empty
/// head; no real timer deadline can be missed.
// Invariant: as `programKernelTimerDeadline`; `signal` is pinned initialized
// storage shared by the machine hook and this worker, one signal per shard.
@_semantics("tarwin.context.any")
@discardableResult
public func programKernelTimerDeadlineFromPost<Hardware: DeepDeadlineTimerHardware>(
  signal: borrowing KernelTimerDeadlineSignal,
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  timers: UnsafePointer<KernelTimerSpace>, shard: Int, clock: SystemClocks,
  hardware: inout Hardware
) -> KernelTimerDeadlinePublicationPass? {
  guard signal.begin() else { return nil }
  let result = unsafe programKernelTimerDeadline(
    lane: &lane, source: source, timers: timers, shard: shard,
    clock: clock, hardware: &hardware)
  let again = signal.finish()
  return KernelTimerDeadlinePublicationPass(
    mutation: result?.mutation ?? false, comparator: result?.comparator ?? nil, again: again)
}

/// Publish one shard's current earliest programmed window and replan the
/// owning CPU's architectural comparator in the same serialized operation.
/// This is the normal lane-worker operation after
/// `KernelTimerDeadlineSignal` reports that a new earliest timer was armed.
/// The result is the deep lane's exact mutation/comparator state, or nil when
/// `source` is not a live Monotonic registration or `shard` is invalid.
// Invariant: called on the lane's owning CPU under its serialization;
// `hardware` is that lane's comparator and `timers` is pinned kernel storage
// valid for `shard`. No handle-table, port or timer-shard lock is held.
@_semantics("tarwin.context.any")
@discardableResult
public func programKernelTimerDeadline<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  timers: UnsafePointer<KernelTimerSpace>, shard: Int, clock: SystemClocks,
  hardware: inout Hardware
) -> DeepTimerReplanResult<Bool>? {
  let shardCount = unsafe timers.pointee.shardCount
  guard lane.deadlineSourceDomain(source) == .monotonic,
    shard >= 0, shard < shardCount
  else { return nil }
  let deadline = unsafe timers.pointee.nextDeadline(shard: shard)
  return lane.publishDeadlineSourceAndReplan(
    source,
    publication: kernelTimerDeepDeadlinePublication(deadline),
    clock: clock, hardware: &hardware)
}

/// Exact evidence of one system-resume republication pass over the timer
/// shard sources of a deep lane. `sources` is the fixed number of source
/// records the composition owns in that lane, `republished` the number whose
/// current shard head was written to the center, and `comparator` the one
/// final architectural-timer decision made from the whole post-resume center.
public struct KernelTimerDeadlineResumePass: Equatable, Sendable {
  public let sources: Int
  public let republished: Int
  public let comparator: DeepTicklessUpdate

  @_semantics("tarwin.context.any")
  public init(sources: Int, republished: Int, comparator: DeepTicklessUpdate) {
    self.sources = sources
    self.republished = republished
    self.comparator = comparator
  }
}

/// Republish every timer-shard source a composition owns in `lane` after a
/// system sleep, then replan the lane's architectural comparator exactly
/// once. This is the multi-source form of the rule at the top of this file:
/// `KernelTimerSpace.systemSlept(for:)` changes every shard outside the
/// ordinary hook path, so posting one signal a shard would only recreate the
/// pre-sleep edge-work queue. Resume instead reads each shard's authoritative
/// post-sleep head directly.
///
/// `sources` is pinned fixed storage of the shard/source records currently
/// assigned to this lane, normally one shard for its CPU plus any shards
/// CPU-offline migration moved here. The records are copyable precisely so a
/// rendezvous can rebuild this assignment array without moving the
/// noncopyable routers that perform registration operations. This is not a
/// scan of the timer space: shards owned by other lanes must not appear, and
/// a lane with no migrated or same-indexed shard passes an empty buffer.
/// Every registration is validated before the first publication. Nil means a
/// record is not a live Monotonic registration of this lane, its diagnostic
/// token is zero or does not match the registration, or its shard is outside
/// the timer space; because validation is a separate bounded pass,
/// that refusal leaves both the center and the comparator untouched. After
/// validation the lane serialization excludes unregistration, so the
/// publication pass cannot partially fail in a correct composition.
///
/// The comparator is deliberately not written once per shard. Publications
/// only mutate center state; one final replan then sees the complete
/// post-resume center, including a Boot timer made due by the accumulated
/// sleep offset. The cost is two bounded passes over the fixed source-record
/// buffer plus one comparator replan, never the number of armed timer objects.
// Invariant: called on the lane's owning CPU under its serialization, after
// `KernelTimerSpace.systemSlept(for:)` has completed and before the lane is
// relied on again. `sources` is pinned initialized storage whose every record
// belongs to this lane; `hardware` is this lane's comparator and `timers` is
// pinned kernel storage. No handle-table, port or timer-shard lock is held.
@_semantics("tarwin.context.any")
@discardableResult
public func reprogramKernelTimerDeadlineLaneAfterSleep<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane,
  sources: UnsafeBufferPointer<KernelTimerDeadlineLaneSource>,
  timers: UnsafePointer<KernelTimerSpace>, clock: SystemClocks,
  hardware: inout Hardware
) -> KernelTimerDeadlineResumePass? {
  let shardCount = unsafe timers.pointee.shardCount
  for index in 0..<sources.count {
    guard let record = unsafe sources.baseAddress?.advanced(by: index) else { return nil }
    let source = unsafe record.pointee.source
    let token = unsafe record.pointee.token
    let shard = unsafe record.pointee.shard
    guard lane.deadlineSourceDomain(source) == .monotonic,
      lane.deadlineSourceToken(source) == token,
      token != 0, shard >= 0, shard < shardCount
    else { return nil }
  }

  var republished = 0
  for index in 0..<sources.count {
    let record = unsafe sources.baseAddress!.advanced(by: index)
    let source = unsafe record.pointee.source
    let shard = unsafe record.pointee.shard
    guard unsafe publishKernelTimerDeadline(
      lane: &lane, source: source, timers: timers, shard: shard)
    else { return nil }
    republished += 1
  }
  let comparator = lane.replanComparator(clock: clock, hardware: &hardware)
  return KernelTimerDeadlineResumePass(
    sources: sources.count, republished: republished, comparator: comparator)
}

/// Whether the pre-drain comparator-interrupt root is both this timer shard's
/// source and already due. As with other external center sources, a shard due
/// behind another owner's root is deliberately left for the next bounded pass
/// after that owner drains; one interrupt window does not grow with the
/// number of deadline-owning subsystems.
@_semantics("tarwin.context.any")
public func kernelTimerDeadlineSourceDue(
  batch: DeepTimerInterruptBatch, source: DeepDeadlineKey
) -> Bool {
  guard let deadline = batch.deadline else { return false }
  return deadline.source == source && deadline.due
}

/// The bounded timer-shard work of one split comparator interrupt. `fired`
/// is the number of armed timers considered by the shard pass, `next` is the
/// shard's post-drain earliest window, and `republished` is whether that
/// window was written back to the center. All are zero/nil/false when the
/// pre-drain root was not this due source. Nil means `source` is not a live
/// Monotonic registration or the shard is invalid, so the composition must
/// not route interrupt work through it.
public struct KernelTimerDeadlineDrain: Equatable, Sendable {
  public let fired: Int
  public let next: UInt64?
  public let republished: Bool

  @_semantics("tarwin.context.any")
  public init(fired: Int, next: UInt64?, republished: Bool) {
    self.fired = fired
    self.next = next
    self.republished = republished
  }
}

/// Fire at most `limit` due timers in this comparator source's shard and
/// republish its post-drain earliest window, without writing the
/// architectural comparator. The interrupt owner calls this only when
/// `kernelTimerDeadlineSourceDue` is true, then finishes the split interrupt
/// once so every implicated owner shares one final comparator program.
///
/// The firing uses the context machine's Monotonic clock and constructs the
/// production port reach inside `KernelTimerContext`. Boot timers are
/// therefore evaluated with the timer table's accumulated sleep offset,
/// including a deadline reached while every CPU slept. If `limit` is reached
/// the republished deadline is still due and the final replan produces
/// another immediate pass rather than dropping the backlog.
// Invariant: `lane`, `batch` and `source` belong to one serialized split
// comparator interrupt; `context` is the interrupt owner's timer context
// over pinned kernel spaces, `timers` is the same pinned timer space it
// reaches, and `shard` is valid there. No handle-table, port or timer-shard
// lock is held.
@_semantics("tarwin.context.any")
@discardableResult
public func drainKernelTimerDeadline<M: TimerCallMachine>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  batch: DeepTimerInterruptBatch, context: KernelTimerContext<M>,
  timers: UnsafePointer<KernelTimerSpace>, shard: Int, limit: Int = 64
) -> KernelTimerDeadlineDrain? {
  let shardCount = unsafe timers.pointee.shardCount
  guard lane.deadlineSourceDomain(source) == .monotonic,
    shard >= 0, shard < shardCount
  else { return nil }
  guard kernelTimerDeadlineSourceDue(batch: batch, source: source) else {
    return KernelTimerDeadlineDrain(fired: 0, next: nil, republished: false)
  }
  let fired = context.fireBounded(shard: shard, limit: limit)
  let republished = unsafe publishKernelTimerDeadline(
    lane: &lane, source: source, timers: timers, shard: shard)
  return KernelTimerDeadlineDrain(
    fired: fired.fired, next: fired.next, republished: republished)
}
