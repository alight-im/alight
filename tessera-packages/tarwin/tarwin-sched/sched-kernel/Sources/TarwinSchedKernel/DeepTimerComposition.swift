import TarwinSched
import TarwinTime
import TarwinTimeDeep

/// The scheduler-owned wake as a deep deadline-center publication. The
/// scheduler's slice end, cluster-pass deadline and thread-sleep queue are
/// already coalesced into one Monotonic window before this conversion; they
/// are one center source, never one registration per thread.
@_semantics("tarwin.context.any")
public func kernelSchedulerDeepDeadlinePublication(
  _ wake: SchedulerWakeProgramming
) -> DeepDeadlinePublication {
  switch wake {
  case .none: return .none
  case .atMonotonic(let deadline): return .windowEnd(deadline)
  case .unavailable: return .unavailable
  }
}

/// Register the scheduler's one coalesced wake source of a deep per-CPU
/// lane. Scheduler deadlines are Monotonic by construction; registering them
/// anywhere else would reinterpret the same instant on another clock. The
/// token is the composition's stable diagnostic identity of this source.
@_semantics("tarwin.context.any")
public func registerKernelSchedulerDeadlineSource(
  lane: inout DeepTimerLane, token: UInt64
) -> DeepDeadlineKey? {
  lane.registerDeadlineSource(token: token, domain: .monotonic)
}

/// The scheduler execution-source identity token of one processor's deep
/// lane. The high bit reserves the kernel-scheduler namespace from the small
/// queue identities used by timer lanes, while the low bits are the same
/// nonzero processor identity `KernelScheduler.compose` gives the processor's
/// run queue and sleep-timer queue. This source carries only slice and
/// cluster-pass wake evidence; the sleep queue has its own exact typed
/// system-clock registration whose token is the queue identity itself.
@_semantics("tarwin.context.any")
public func kernelSchedulerDeepDeadlineToken(on cpu: Int) -> UInt64? {
  guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu) else { return nil }
  return (UInt64(1) << 63) | identity
}

/// Positive identity evidence for the scheduler registration of one deep
/// per-CPU lane. The key alone proves ownership and generation inside the
/// center; binding it to the processor's namespaced token additionally
/// proves that the registration was made as this processor's scheduler
/// source, not merely as some other live Monotonic source. Validation is
/// constant-time and is repeated at use because withdrawing the registration
/// invalidates the key.
public struct KernelSchedulerDeepDeadlineBinding: Equatable, Sendable {
  public let cpu: Int
  public let key: DeepDeadlineKey
  public let token: UInt64

  // Invariant: `lane` is borrowed only for the three indexed center queries;
  // the binding stores no lane pointer or ownership.
  @_semantics("tarwin.context.any")
  public init?(cpu: Int, key: DeepDeadlineKey, lane: borrowing DeepTimerLane) {
    guard let token = kernelSchedulerDeepDeadlineToken(on: cpu),
      lane.deadlineSourceDomain(key) == .monotonic,
      lane.deadlineSourceToken(key) == token
    else { return nil }
    self.cpu = cpu
    self.key = key
    self.token = token
  }

  /// Whether the binding still names a live scheduler registration in
  /// `lane`. False is composition evidence: the caller must not publish,
  /// program or route an interrupt through the old key.
  @_semantics("tarwin.context.any")
  public func isValid(in lane: borrowing DeepTimerLane) -> Bool {
    lane.deadlineSourceDomain(key) == .monotonic && lane.deadlineSourceToken(key) == token
  }

}

/// Register the scheduler source with its exact processor identity. This is
/// the preferred construction for a fixed kernel composition; the raw-token
/// form remains available only to owners that compose equivalent positive
/// identity evidence themselves.
// Invariant: the lane's own registration operation validates center storage;
// construction then reads only the live registration it just made.
@_semantics("tarwin.context.any")
public func registerKernelSchedulerDeadlineSource(
  lane: inout DeepTimerLane, cpu: Int
) -> KernelSchedulerDeepDeadlineBinding? {
  guard let token = kernelSchedulerDeepDeadlineToken(on: cpu),
    let key = lane.registerDeadlineSource(token: token, domain: .monotonic)
  else { return nil }
  return KernelSchedulerDeepDeadlineBinding(cpu: cpu, key: key, lane: lane)
}

/// Register the exact projection of one processor's scheduler sleep queue.
/// Unlike the namespaced execution source, this registration is the typed
/// external system-clock projection TS-256 describes: its center token is
/// exactly the queue's nonzero construction identity, so migration and queue
/// mutation can prove key/queue agreement before destructive export.
@_semantics("tarwin.context.any")
public func registerKernelSchedulerSleepTimerDeadlineSource(
  lane: inout DeepTimerLane, cpu: Int
) -> DeepSystemClockRefreshBinding? {
  guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu),
    let key = lane.registerDeadlineSource(token: identity, domain: .monotonic)
  else { return nil }
  return DeepSystemClockRefreshBinding(domain: .monotonic, key: key, queueIdentity: identity)
}

/// Identity-validated form of the exact sleep-queue registration. The key's
/// owner and generation are checked in the live center, while token equality
/// and the nonzero CPU construction identity prove that it names this exact
/// queue rather than another Monotonic projection.
@_semantics("tarwin.context.any")
public func kernelSchedulerSleepTimerDeadlineBinding(
  cpu: Int, key: DeepDeadlineKey, lane: borrowing DeepTimerLane
) -> DeepSystemClockRefreshBinding? {
  guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu),
    lane.deadlineSourceDomain(key) == .monotonic,
    lane.deadlineSourceToken(key) == identity
  else { return nil }
  return DeepSystemClockRefreshBinding(domain: .monotonic, key: key, queueIdentity: identity)
}

/// The two scheduler-owned registrations in one deep lane. `execution`
/// carries only run-queue slice and cluster-pass evidence; `sleepTimer`
/// carries the exact projection of the processor's sleep queue. Keeping the
/// sources separate lets typed system-clock migration republish queue
/// ownership without erasing or inventing scheduling-event evidence, while
/// the lane still resolves both through the one architectural comparator.
public struct KernelSchedulerDeepDeadlineSources: Equatable, Sendable {
  public let execution: KernelSchedulerDeepDeadlineBinding
  public let sleepTimer: DeepSystemClockRefreshBinding

  @_semantics("tarwin.context.any")
  public init(
    execution: KernelSchedulerDeepDeadlineBinding,
    sleepTimer: DeepSystemClockRefreshBinding
  ) {
    self.execution = execution
    self.sleepTimer = sleepTimer
  }

  @_semantics("tarwin.context.any")
  public init?(
    cpu: Int, executionKey: DeepDeadlineKey, sleepTimerKey: DeepDeadlineKey,
    lane: borrowing DeepTimerLane
  ) {
    guard let execution = KernelSchedulerDeepDeadlineBinding(
      cpu: cpu, key: executionKey, lane: lane),
      let sleepTimer = kernelSchedulerSleepTimerDeadlineBinding(
        cpu: cpu, key: sleepTimerKey, lane: lane)
    else { return nil }
    self.init(execution: execution, sleepTimer: sleepTimer)
  }

  /// Whether both registrations are live with their exact tokens in `lane`.
  @_semantics("tarwin.context.any")
  public func isValid(in lane: borrowing DeepTimerLane) -> Bool {
    guard let identity = kernelSchedulerSleepQueueIdentity(on: execution.cpu)
    else { return false }
    return execution.isValid(in: lane)
      && sleepTimer.queueIdentity == identity
      && lane.deadlineSourceDomain(sleepTimer.key) == .monotonic
      && lane.deadlineSourceToken(sleepTimer.key) == sleepTimer.queueIdentity
  }

  /// Positive ownership evidence for mutating or draining the exact sleep
  /// queue behind `sleepTimer`. This is the generic typed system-clock rule:
  /// live Monotonic registration, token equal to the nonzero queue
  /// construction identity, same clock meaning and no system-wake capability.
  @_semantics("tarwin.context.any")
  public func ownsSleepQueue(
    _ queue: borrowing OneShotTimers, in lane: borrowing DeepTimerLane
  ) -> Bool {
    guard let identity = kernelSchedulerSleepQueueIdentity(on: execution.cpu)
    else { return false }
    return queue.queueIdentity == identity
      && sleepTimer.queueIdentity == identity
      && queue.timerDomain == .monotonic
      && !queue.acceptsWakeSources
      && lane.deadlineSourceDomain(sleepTimer.key) == .monotonic
      && lane.deadlineSourceToken(sleepTimer.key) == identity
  }

  /// Whether a center root key routes work to either scheduler-owned source.
  @_semantics("tarwin.context.any")
  public func owns(root source: DeepDeadlineKey) -> Bool {
    source == execution.key || source == sleepTimer.key
  }
}

/// Withdraw the scheduler source after its processor's scheduler evacuation
/// has transferred every sleep timer and the lane is being taken out of use.
/// Identity validation happens before withdrawal: a wrong or already dead key
/// is false evidence and removes nothing. The destination processors' own
/// scheduler sources continue to carry the migrated work; registration
/// ownership is not moved through this operation.
@_semantics("tarwin.context.any")
@discardableResult
public func withdrawKernelSchedulerDeadlineSource(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding
) -> Bool {
  guard binding.isValid(in: lane) else { return false }
  return lane.unregisterDeadlineSource(binding.key)
}

/// Restore a processor's scheduler registration after the CPU-offline
/// transition that withdrew it. The architectural comparator may have lost
/// its compare while the processor was off, and a foreign withdrawal path
/// cannot have repaired it, so restoration first discards the lane's
/// comparator belief. The next scheduler program therefore writes from the
/// lane's proven center state rather than trusting a stale compare word. The
/// new registration itself carries no scheduler wake until the processor's
/// first settle publishes one.
// Invariant: as the CPU-indexed registration form; the lane is serialized
// with every other owner publication.
@_semantics("tarwin.context.any")
public func restoreKernelSchedulerDeadlineSourceAfterHardwareLoss(
  lane: inout DeepTimerLane, cpu: Int
) -> KernelSchedulerDeepDeadlineBinding? {
  guard kernelSchedulerDeepDeadlineToken(on: cpu) != nil else { return nil }
  lane.noteComparatorHardwareLost()
  return registerKernelSchedulerDeadlineSource(lane: &lane, cpu: cpu)
}

/// Publish the scheduler's already coalesced wake without touching the
/// architectural comparator. Normal scheduler mutations use
/// `programKernelSchedulerWake`, whose publication and comparator replanning
/// are one serialized operation. This publication-only form is for the middle
/// of a split comparator interrupt: the owner drains and republishes its
/// queues there, and `finishKernelSchedulerComparatorInterrupt` makes the
/// single comparator program from the final center state.
@_semantics("tarwin.context.any")
@discardableResult
public func publishKernelSchedulerWake(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  schedulerWake: SchedulerWakeProgramming
) -> Bool {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return false }
  return lane.publishDeadlineSource(
    source, publication: kernelSchedulerDeepDeadlinePublication(schedulerWake))
}

/// Publish the scheduler source inside a split comparator interrupt and
/// return the same idle wake evidence a normal program would have produced,
/// without writing the architectural comparator. The comparator is written
/// once by `finishKernelSchedulerComparatorInterrupt` after every implicated
/// owner has drained. `counter` is the lane hardware's counter sampled in the
/// same serialized interrupt pass; re-reading a clock is not part of the
/// publication.
// Invariant: as `publishKernelSchedulerWake`; `counter` belongs to the
// clock's epoch and is sampled under the same lane serialization.
@_semantics("tarwin.context.any")
public func publishKernelSchedulerWakeResult(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks, counter: UInt64
) -> KernelSchedulerWakeResult? {
  guard publishKernelSchedulerWake(
    lane: &lane, source: source, schedulerWake: schedulerWake)
  else { return nil }
  guard let deadline = monotonicDeadline(in: lane, clock: clock, counter: counter)
  else { return .unavailable }
  return .programmed(deadline)
}

// Invariant: `clock` is the composition's clock and `counter` a counter in
// its epoch, sampled after the lane mutation under the same serialization.
@_semantics("tarwin.context.any")
private func monotonicDeadline(
  in lane: borrowing DeepTimerLane, clock: SystemClocks, counter: UInt64
) -> UInt64?? {
  guard let now = clock.read(counter: counter) else { return nil }
  if lane.hasUnavailableDeadlineEvidence { return .some(now.monotonic) }
  guard let next = lane.nextDeadline(at: now) else { return .some(nil) }
  if next.boot <= now.boot { return .some(now.monotonic) }
  let delta = next.boot - now.boot
  guard delta <= UInt64.max - now.monotonic else { return nil }
  return .some(now.monotonic + delta)
}

// Invariant: `hardware` is the lane's comparator, already updated by the
// tickless operation whose update this interprets; reading its counter does
// not mutate that program.
@_semantics("tarwin.context.any")
private func wakeResult<Hardware: DeepDeadlineTimerHardware>(
  update: DeepTicklessUpdate, lane: borrowing DeepTimerLane,
  clock: SystemClocks, hardware: inout Hardware
) -> KernelSchedulerWakeResult {
  switch update {
  case .idle:
    let counter = hardware.readCounter()
    guard let deadline = monotonicDeadline(in: lane, clock: clock, counter: counter)
    else { return .unavailable }
    return .programmed(deadline)
  case .fireNow:
    let counter = hardware.readCounter()
    guard let now = clock.read(counter: counter) else { return .unavailable }
    return .programmed(now.monotonic)
  case .armed:
    let counter = hardware.readCounter()
    guard let deadline = monotonicDeadline(in: lane, clock: clock, counter: counter)
    else { return .unavailable }
    return .programmed(deadline)
  case .unavailable, .clockUnreadable:
    return .unavailable
  case .programmingRefused:
    return .refused
  }
}

/// The routing evidence of one consumed deep comparator interrupt.
/// `schedulerWorkDue` is true only when the center root sampled before any
/// drain is both the scheduler source and already due. The scheduler may be
/// due behind another source's root; it is deliberately not routed then. Its
/// owner is reached by the next bounded pass after the earlier owner drains,
/// which keeps one interrupt window independent of the number of subsystems
/// with work due.
public struct KernelSchedulerComparatorInterruptBegin: Equatable, Sendable {
  public let batch: DeepTimerInterruptBatch
  public let schedulerWorkDue: Bool

  @_semantics("tarwin.context.any")
  public init(batch: DeepTimerInterruptBatch, schedulerWorkDue: Bool) {
    self.batch = batch
    self.schedulerWorkDue = schedulerWorkDue
  }
}

/// The end of one split deep comparator interrupt. `update` is the exact
/// comparator state after every implicated owner has drained; when it is
/// `.fireNow` the owner owes another bounded pass rather than idle entry.
/// `wake` is the same Monotonic idle evidence `programKernelSchedulerWake`
/// returns, computed from the final center state.
public struct KernelSchedulerComparatorInterruptEnd: Equatable, Sendable {
  public let update: DeepTicklessUpdate
  public let wake: KernelSchedulerWakeResult

  @_semantics("tarwin.context.any")
  public init(update: DeepTicklessUpdate, wake: KernelSchedulerWakeResult) {
    self.update = update
    self.wake = wake
  }
}

/// Consume a deep comparator interrupt, drain the lane-owned bounded batch
/// and identify whether the scheduler source formed the due pre-drain center
/// root. When `schedulerWorkDue` is true the composition runs
/// `KernelScheduler.interruptThreadWork` before finishing the interrupt;
/// while doing so, scheduler wake publications use `publishKernelSchedulerWake`
/// rather than programming the comparator a second time. When it is false the
/// root belongs to the lane or another external owner, and the scheduler
/// waits for the bounded pass that reaches its own source.
///
/// Nil means the supplied registration is not the scheduler's live Monotonic
/// source. That is a composition error: the interrupt is deliberately not
/// consumed behind a key that cannot route scheduler work.
// Invariant: writes only below `output.count`, through the lane's bounded
// batch operation. The caller of this `@unsafe` function vouches that the
// output storage is writable and that the lane is serialized with every
// owner publication and with the scheduler work invoked before finishing.
@_semantics("tarwin.context.any")
@unsafe public func beginKernelSchedulerComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, schedulerSource: DeepDeadlineKey,
  clock: SystemClocks, hardware: inout Hardware,
  into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
) -> KernelSchedulerComparatorInterruptBegin? {
  guard lane.deadlineSourceDomain(schedulerSource) == .monotonic else { return nil }
  let batch = unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: output)
  var schedulerWorkDue = false
  if let deadline = batch.deadline {
    schedulerWorkDue = deadline.source == schedulerSource && deadline.due
  }
  return KernelSchedulerComparatorInterruptBegin(
    batch: batch, schedulerWorkDue: schedulerWorkDue)
}

/// Finish a split deep comparator interrupt after the owner named by the
/// pre-drain root has drained and republished. The final replan is the only
/// comparator write needed for the whole pass when the scheduler used the
/// publication-only helper in the middle.
// Invariant: `lane`, `clock` and `hardware` are the same serialized objects
// passed to the matching begin operation.
@_semantics("tarwin.context.any")
@discardableResult
public func finishKernelSchedulerComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, clock: SystemClocks, hardware: inout Hardware
) -> KernelSchedulerComparatorInterruptEnd {
  let update = lane.finishComparatorInterrupt(clock: clock, hardware: &hardware)
  return KernelSchedulerComparatorInterruptEnd(
    update: update, wake: wakeResult(update: update, lane: lane, clock: clock, hardware: &hardware))
}

/// Publish the scheduler's execution and exact sleep-queue projections into
/// one deep lane without touching the architectural comparator. Both live
/// registrations are validated before either center write; under the lane
/// serialization that validation makes publication failure unreachable, and
/// a composition error is false evidence rather than a partial owner update.
// Invariant: the lane is serialized with every owner publication. Both keys
// were registered for their respective sources before this operation.
@_semantics("tarwin.context.any")
@discardableResult
public func publishKernelSchedulerWakeSources(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  schedulerWake: KernelSchedulerWakeSources
) -> Bool {
  guard sources.isValid(in: lane) else { return false }
  let execution = lane.publishDeadlineSource(
    sources.execution.key,
    publication: kernelSchedulerDeepDeadlinePublication(schedulerWake.execution))
  let sleep = lane.publishDeadlineSource(
    sources.sleepTimer.key,
    publication: kernelSchedulerDeepDeadlinePublication(schedulerWake.sleepTimers))
  return execution && sleep
}

/// Publication-only split-interrupt form for the two-source scheduler
/// composition. The result is idle evidence of the final center root; the
/// one hardware write remains reserved for the interrupt finish operation.
// Invariant: as `publishKernelSchedulerWakeSources`; `counter` is sampled
// in the clock's epoch under the same serialization.
@_semantics("tarwin.context.any")
public func publishKernelSchedulerWakeSourcesResult(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  schedulerWake: KernelSchedulerWakeSources, clock: SystemClocks, counter: UInt64
) -> KernelSchedulerWakeResult? {
  guard publishKernelSchedulerWakeSources(
    lane: &lane, sources: sources, schedulerWake: schedulerWake)
  else { return nil }
  guard let deadline = monotonicDeadline(in: lane, clock: clock, counter: counter)
  else { return .unavailable }
  return .programmed(deadline)
}

/// Publish both scheduler-owned projections and reprogram the owning CPU's
/// comparator once. This is the deep `KernelSchedulerPlatform.programWake`
/// composition: ordinary scheduler mutation, center publication and the
/// architectural compare are one serialized operation, while timer-object
/// and accounting registrations continue to participate independently in
/// the same center root. Refusal occurs before either publication when the
/// exact source identities no longer validate.
// Invariant: as `publishKernelSchedulerWakeSources`; hardware is the lane's
// owning-CPU comparator.
@_semantics("tarwin.context.any")
public func programKernelSchedulerWakeSources<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  schedulerWake: KernelSchedulerWakeSources, clock: SystemClocks,
  hardware: inout Hardware
) -> KernelSchedulerWakeResult {
  guard publishKernelSchedulerWakeSources(
    lane: &lane, sources: sources, schedulerWake: schedulerWake)
  else { return .refused }
  let update = lane.replanComparator(clock: clock, hardware: &hardware)
  return wakeResult(update: update, lane: lane, clock: clock, hardware: &hardware)
}

/// Begin a split deep comparator interrupt for the two-source scheduler
/// composition. Scheduler thread work is routed when the due pre-drain root
/// is either the execution projection or the exact sleep-queue projection;
/// both are scheduler-owned work even though they remain distinct center
/// registrations for migration ownership.
// Invariant: as the single-source interrupt form.
@_semantics("tarwin.context.any")
@unsafe public func beginKernelSchedulerComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  clock: SystemClocks, hardware: inout Hardware,
  into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
) -> KernelSchedulerComparatorInterruptBegin? {
  guard sources.isValid(in: lane) else { return nil }
  let batch = unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: output)
  var schedulerWorkDue = false
  if let deadline = batch.deadline {
    schedulerWorkDue = sources.owns(root: deadline.source) && deadline.due
  }
  return KernelSchedulerComparatorInterruptBegin(
    batch: batch, schedulerWorkDue: schedulerWorkDue)
}

/// Publish the scheduler's coalesced wake source into one deep per-CPU lane
/// and replan that lane's architectural comparator in the same serialized
/// operation. This is the `KernelSchedulerPlatform.programWake`
/// implementation for a kernel whose timer objects and CPU-accounting queues
/// are independent center sources: it deliberately publishes only the
/// scheduler source, then programs from the center root that includes those
/// other owners. A registration in any domain other than Monotonic is a
/// composition error because the scheduler's deadlines are Monotonic.
///
/// The returned deadline is idle evidence, not necessarily the scheduler's
/// own window: it is the center's earliest concrete wake carried to
/// Monotonic time. Unproven deadline evidence is returned as the present,
/// so the idle governor cannot enter a deep state while a timer owner cannot
/// prove when it must be retested.
@_semantics("tarwin.context.any")
public func programKernelSchedulerWake<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks,
  hardware: inout Hardware
) -> KernelSchedulerWakeResult {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return .refused }
  let result = lane.publishDeadlineSourceAndReplan(
    source,
    publication: kernelSchedulerDeepDeadlinePublication(schedulerWake),
    clock: clock, hardware: &hardware)
  guard result.mutation, let update = result.comparator else { return .refused }
  return wakeResult(update: update, lane: lane, clock: clock, hardware: &hardware)
}

/// Identity-validated form of `publishKernelSchedulerWake`. A binding whose
/// registration was withdrawn, replaced or made for another source is false
/// publication evidence before center state changes.
// Invariant: as the key-taking form; validation is the same live-center
// query the mutation itself performs.
@_semantics("tarwin.context.any")
@discardableResult
public func publishKernelSchedulerWake(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  schedulerWake: SchedulerWakeProgramming
) -> Bool {
  guard binding.isValid(in: lane) else { return false }
  return publishKernelSchedulerWake(
    lane: &lane, source: binding.key, schedulerWake: schedulerWake)
}

/// Identity-validated form of `publishKernelSchedulerWakeResult`.
// Invariant: as the key-taking form.
@_semantics("tarwin.context.any")
public func publishKernelSchedulerWakeResult(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks, counter: UInt64
) -> KernelSchedulerWakeResult? {
  guard binding.isValid(in: lane) else { return nil }
  return publishKernelSchedulerWakeResult(
    lane: &lane, source: binding.key, schedulerWake: schedulerWake,
    clock: clock, counter: counter)
}

/// Identity-validated form of `beginKernelSchedulerComparatorInterrupt`.
/// Nil means either the bounded interrupt entry refused or the registration
/// does not positively prove this processor's scheduler source; neither case
/// routes scheduler work behind ambiguous center evidence.
// Invariant: as the key-taking form.
@_semantics("tarwin.context.any")
@unsafe public func beginKernelSchedulerComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  clock: SystemClocks, hardware: inout Hardware,
  into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
) -> KernelSchedulerComparatorInterruptBegin? {
  guard binding.isValid(in: lane) else { return nil }
  return unsafe beginKernelSchedulerComparatorInterrupt(
    lane: &lane, schedulerSource: binding.key, clock: clock,
    hardware: &hardware, into: output)
}

/// Identity-validated form of `programKernelSchedulerWake`. Refusal occurs
/// before publication when the registration does not positively prove this
/// processor's scheduler source, so a same-domain registration belonging to
/// another subsystem cannot carry the scheduler's projection.
// Invariant: as the key-taking form.
@_semantics("tarwin.context.any")
public func programKernelSchedulerWake<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks,
  hardware: inout Hardware
) -> KernelSchedulerWakeResult {
  guard binding.isValid(in: lane) else { return .refused }
  return programKernelSchedulerWake(
    lane: &lane, source: binding.key, schedulerWake: schedulerWake,
    clock: clock, hardware: &hardware)
}

/// Publish the scheduler's coalesced wake from a CPU other than the lane
/// owner and produce the owner-kick evidence inside the same serialized lane
/// operation. The mutation is exactly the local publication; only the
/// architectural comparator write is absent, because that hardware remains
/// exclusive to the owning CPU. A wrong or dead key fails closed before the
/// center changes and carries no evidence.
// Invariant: `counter` is the publishing CPU's sample of the one admitted
// counter epoch, taken under the lane serialization described by
// `DeepTimerLane.publishDeadlineSourceAndRemoteNeed`.
@_semantics("tarwin.context.any")
public func publishKernelSchedulerWakeAndRemoteNeed(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard lane.deadlineSourceDomain(source) == .monotonic else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return lane.publishDeadlineSourceAndRemoteNeed(
    source,
    publication: kernelSchedulerDeepDeadlinePublication(schedulerWake),
    clock: clock, counter: counter)
}

/// Identity-validated foreign-CPU scheduler publication. A binding whose
/// registration was withdrawn, replaced or made for another source is false
/// evidence before mutation; a live binding carries the exact post-mutation
/// center root and comparator belief that decide whether the owning CPU must
/// be kicked.
// Invariant: as the key-taking form.
@_semantics("tarwin.context.any")
public func publishKernelSchedulerWakeAndRemoteNeed(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard binding.isValid(in: lane) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return publishKernelSchedulerWakeAndRemoteNeed(
    lane: &lane, source: binding.key, schedulerWake: schedulerWake,
    clock: clock, counter: counter)
}

/// Migrate one bounded batch between two processors' exact scheduler sleep
/// queues, applying the ownership half of the comparator contract that the
/// executing CPU can prove. Both live key/queue identity pairs are validated
/// before destructive export. A migration executing on either owner uses the
/// typed owner-local system-clock form: export, projection publication and
/// that owner's architectural comparator repair are one serialized operation
/// before the function returns. A migration executing anywhere else never
/// writes owner hardware and instead carries the exact remote-owner evidence
/// of the same post-migration center state.
///
/// When an owner performed the migration, its returned need is computed
/// after the serialized repair. It is therefore ordinarily quiet: the
/// scheduler must not pay a self-interrupt for a comparator already made
/// exact. A lost or refused repair still leaves the lane's comparator belief
/// absent or stale, and the same exact evidence then names the owner action
/// needed to close that hole. The other owner's hardware is never written
/// here; its need remains foreign evidence whenever movement occurred.
///
/// Validation or plan-construction refusal is nondestructive. On either
/// owner the unchanged local center is still replanned in the same
/// invocation, because that serialized access may be the first evidence that
/// hardware lost its compare; no queue or center mutation is invented to
/// perform that repair.
// Invariant: writes at most `output.count` migration entries. The caller of
// this `@unsafe` function vouches that the output is writable, both queues
// and lanes are distinct pinned objects, all of them are serialized together
// for the migration, and `hardware` is the executing CPU's comparator when
// `executingCPU` names either lane owner. A nil or foreign executing CPU is
// not ownership of either lane and its hardware parameter is never used.
// `counter` is one sample of the admitted machine-wide counter epoch used
// for projection and remote evidence.
@_semantics("tarwin.context.any")
@unsafe public func migrateKernelSchedulerSleepTimerQueueBatch<Hardware: DeepDeadlineTimerHardware>(
  from sourceCPU: Int, to destinationCPU: Int,
  sourceQueue: inout OneShotTimers, destinationQueue: inout OneShotTimers,
  sourceLane: inout DeepTimerLane, destinationLane: inout DeepTimerLane,
  sourceKey: DeepDeadlineKey?, destinationKey: DeepDeadlineKey?,
  executingCPU: Int?, clock: SystemClocks, counter: UInt64,
  hardware: inout Hardware,
  output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
) -> DeepSystemClockMigrationRemote {
  guard let sourceKey, let destinationKey,
    let sourceIdentity = kernelSchedulerSleepQueueIdentity(on: sourceCPU),
    let destinationIdentity = kernelSchedulerSleepQueueIdentity(on: destinationCPU),
    let plan = DeepSystemClockMigrationPlan(
      domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
      sourceQueueIdentity: sourceIdentity, destinationQueueIdentity: destinationIdentity)
  else {
    if executingCPU == sourceCPU {
      _ = sourceLane.replanComparator(clock: clock, hardware: &hardware)
    } else if executingCPU == destinationCPU {
      _ = destinationLane.replanComparator(clock: clock, hardware: &hardware)
    }
    return DeepSystemClockMigrationRemote(
      batch: DeepTimerMigrationBatch(
        moved: 0, remaining: sourceQueue.count, refused: true),
      sourceNeed: nil, destinationNeed: nil)
  }

  if executingCPU == destinationCPU {
    let replanned = unsafe plan.migrateAndReplan(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane, destinationLane: &destinationLane,
      clock: clock, counter: counter, hardware: &hardware, output: output)
    let batch = replanned.mutation
    guard batch.moved != 0 else {
      return DeepSystemClockMigrationRemote(
        batch: batch, sourceNeed: nil, destinationNeed: nil)
    }
    return DeepSystemClockMigrationRemote(
      batch: batch,
      sourceNeed: deepRemoteComparatorNeed(
        clock: clock, lane: sourceLane, counter: counter),
      destinationNeed: deepRemoteComparatorNeed(
        clock: clock, lane: destinationLane, counter: counter))
  }

  if executingCPU == sourceCPU {
    let replanned = unsafe plan.migrateAndReplanSource(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane, destinationLane: &destinationLane,
      clock: clock, counter: counter, hardware: &hardware, output: output)
    let batch = replanned.batch
    guard batch.moved != 0 else {
      return DeepSystemClockMigrationRemote(
        batch: batch, sourceNeed: nil, destinationNeed: nil)
    }
    return DeepSystemClockMigrationRemote(
      batch: batch,
      sourceNeed: deepRemoteComparatorNeed(
        clock: clock, lane: sourceLane, counter: counter),
      destinationNeed: replanned.destinationNeed)
  }

  return unsafe plan.migrateAndRemoteNeed(
    sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
    sourceLane: &sourceLane, destinationLane: &destinationLane,
    clock: clock, counter: counter, output: output)
}

/// Withdraw the scheduler source on its owning CPU and repair that CPU's
/// comparator in the same serialized operation. The source owner must already
/// have transferred every sleep timer and republished every slice or cluster
/// wake that survives on other processors. Once the registration is gone the
/// lane cannot wake for it, so the compare justified only by its window must
/// not survive when later center evidence exists. Identity mismatch or an
/// already dead registration mutates nothing and has no comparator evidence.
// Invariant: as `DeepTimerLane.unregisterDeadlineSourceAndReplan`; the
// hardware is the comparator of the CPU whose lane this is.
@_semantics("tarwin.context.any")
public func withdrawKernelSchedulerDeadlineSourceAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  clock: SystemClocks, hardware: inout Hardware
) -> DeepTimerReplanResult<Bool> {
  guard binding.isValid(in: lane) else {
    return DeepTimerReplanResult(mutation: false, comparator: nil)
  }
  return lane.unregisterDeadlineSourceAndReplan(
    binding.key, clock: clock, hardware: &hardware)
}

/// Interrupt-safe owning-CPU withdrawal and comparator repair. The mask
/// begins before registration identity is validated and remains held through
/// withdrawal and the one-shot program, so a comparator interrupt on the same
/// CPU cannot consume or reprogram center state between those operations.
/// The caller's exact ticket is restored even when the binding is rejected.
/// Masking never serializes another CPU; foreign mutation uses the remote
/// evidence form instead.
// Invariant: as the unmasked form plus the mask/restore contract of
// `DeepTimerLane.unregisterDeadlineSourceAndReplanInterrupts`.
@_semantics("tarwin.context.any")
public func withdrawKernelSchedulerDeadlineSourceAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  clock: SystemClocks, hardware: inout Hardware,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepTimerReplanResult<Bool> {
  let ticket = mask()
  defer { restore(ticket) }
  return withdrawKernelSchedulerDeadlineSourceAndReplan(
    lane: &lane, binding: binding, clock: clock, hardware: &hardware)
}

/// Withdraw the scheduler source from a CPU other than the lane owner and
/// produce exact post-withdrawal owner-kick evidence before the serialized
/// operation ends. Removal cannot make a concrete deadline earlier, so the
/// answer is ordinarily quiet; unavailable evidence and fail-closed clock
/// conversion remain explicit rather than being dropped with the source.
/// Identity mismatch or an already dead registration mutates nothing and
/// carries no evidence.
// Invariant: as `DeepTimerLane.unregisterDeadlineSourceAndRemoteNeed`.
@_semantics("tarwin.context.any")
public func withdrawKernelSchedulerDeadlineSourceAndRemoteNeed(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard binding.isValid(in: lane) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return lane.unregisterDeadlineSourceAndRemoteNeed(
    binding.key, clock: clock, counter: counter)
}

/// Whether one evacuation report is the exact empty-processor evidence needed
/// before a scheduler center registration can be withdrawn. An incomplete
/// scan is not empty evidence even when a bounded pass happened to count no
/// remainder in the window it inspected.
@_semantics("tarwin.context.any")
public func kernelSchedulerEvacuationEmptiedProcessor(
  _ evacuation: KernelSchedulerEvacuation
) -> Bool {
  evacuation.remainingThreads == 0 && evacuation.remainingTimers == 0
    && !evacuation.scanIncomplete
}

/// Owning-CPU scheduler-source withdrawal gated on exact evacuation evidence.
/// The registration is removed only when the report proves no resident thread
/// or sleep timer remains on the processor; otherwise the center keeps the
/// registration that may still carry their wake. This ordering prevents a
/// hotplug continuation from disconnecting the lane while migrated or
/// unmigrated work still depends on it. Refusal mutates nothing and has no
/// comparator evidence.
// Invariant: as `withdrawKernelSchedulerDeadlineSourceAndReplan`.
@_semantics("tarwin.context.any")
public func withdrawEvacuatedKernelSchedulerDeadlineSourceAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  evacuation: KernelSchedulerEvacuation, clock: SystemClocks,
  hardware: inout Hardware
) -> DeepTimerReplanResult<Bool> {
  guard kernelSchedulerEvacuationEmptiedProcessor(evacuation) else {
    return DeepTimerReplanResult(mutation: false, comparator: nil)
  }
  return withdrawKernelSchedulerDeadlineSourceAndReplan(
    lane: &lane, binding: binding, clock: clock, hardware: &hardware)
}

/// Foreign-CPU form of evacuation-gated scheduler withdrawal. This is the
/// hotplug controller's operation once the outgoing processor is quiescent:
/// it cannot program the absent owner's architectural comparator, but it can
/// remove the proven-empty registration and return exact center evidence for
/// any kick the platform still owes. Work left behind or an incomplete scan
/// mutates nothing.
// Invariant: as `withdrawKernelSchedulerDeadlineSourceAndRemoteNeed`.
@_semantics("tarwin.context.any")
public func withdrawEvacuatedKernelSchedulerDeadlineSourceAndRemoteNeed(
  lane: inout DeepTimerLane, binding: KernelSchedulerDeepDeadlineBinding,
  evacuation: KernelSchedulerEvacuation, clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard kernelSchedulerEvacuationEmptiedProcessor(evacuation) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return withdrawKernelSchedulerDeadlineSourceAndRemoteNeed(
    lane: &lane, binding: binding, clock: clock, counter: counter)
}

/// Restore both scheduler registrations after CPU-offline comparator loss,
/// reusing the exact stored pair when it survived center withdrawal as live
/// scheduler identity. Calling this operation is itself positive evidence
/// that the architectural comparator may have been lost, so comparator belief
/// is discarded even when the center registrations are reused. A repeated or
/// disorderly restoration therefore cannot keep trusting a compare word from
/// before the power transition.
///
/// The key-carrying transaction is exact about conflicting center evidence:
/// both keys live with their scheduler tokens are the reused pair; both keys
/// dead are replaced as one transaction; exactly one live key, only one
/// stored key, or a live key carrying another token or domain is a conflict
/// and gains no duplicate projection beside it. Failure to create the sleep
/// registration removes the just-created execution registration rather than
/// leaving hotplug with half of the scheduler composition. Nil keys mean the
/// caller has no previous generation to validate and the operation is the
/// initial/replacement registration transaction.
// Invariant: as `registerKernelSchedulerDeadlineSource`; the keys are the
// caller's stable stored generation for this same lane and CPU, and the lane
// is serialized with every publication, withdrawal and restoration.
@_semantics("tarwin.context.any")
public func restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
  lane: inout DeepTimerLane, cpu: Int,
  executionKey: DeepDeadlineKey?, sleepTimerKey: DeepDeadlineKey?
) -> KernelSchedulerDeepDeadlineSources? {
  guard let schedulerToken = kernelSchedulerDeepDeadlineToken(on: cpu),
    let sleepIdentity = kernelSchedulerSleepQueueIdentity(on: cpu)
  else { return nil }
  lane.noteComparatorHardwareLost()

  if executionKey != nil || sleepTimerKey != nil {
    guard let executionKey, let sleepTimerKey else { return nil }
    let executionDomain = lane.deadlineSourceDomain(executionKey)
    let sleepDomain = lane.deadlineSourceDomain(sleepTimerKey)
    let executionValid = executionDomain == .monotonic
      && lane.deadlineSourceToken(executionKey) == schedulerToken
    let sleepValid = sleepDomain == .monotonic
      && lane.deadlineSourceToken(sleepTimerKey) == sleepIdentity
    if executionValid && sleepValid {
      return KernelSchedulerDeepDeadlineSources(
        cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepTimerKey, lane: lane)
    }
    // A live registration is conflict evidence even when its token is wrong:
    // registering another execution or sleep projection beside it would make
    // later ownership proof ambiguous. Only a pair whose registrations are
    // both dead may be replaced.
    if executionDomain != nil || sleepDomain != nil { return nil }
  }

  guard let execution = registerKernelSchedulerDeadlineSource(lane: &lane, cpu: cpu)
  else { return nil }
  guard let sleepTimer = registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: cpu)
  else {
    _ = lane.unregisterDeadlineSource(execution.key)
    return nil
  }
  return KernelSchedulerDeepDeadlineSources(execution: execution, sleepTimer: sleepTimer)
}

/// Restore both scheduler registrations after CPU-offline comparator loss.
/// This is the no-stored-generation form of the exact restoration transaction
/// above: the platform has no live pair to reuse, so both registrations are
/// created after comparator belief is discarded.
// Invariant: as the key-carrying form.
@_semantics("tarwin.context.any")
public func restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
  lane: inout DeepTimerLane, cpu: Int
) -> KernelSchedulerDeepDeadlineSources? {
  restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
    lane: &lane, cpu: cpu, executionKey: nil, sleepTimerKey: nil)
}

/// Withdraw both scheduler sources on their owning CPU and repair that CPU's
/// comparator once. Both live registrations are validated before either is
/// removed. The sleep source is removed first and the execution source's
/// removal carries the single comparator repair, so no intermediate repair
/// can treat queue evidence as though it were scheduling-event evidence.
// Invariant: both registrations are serialized with the lane; hardware is
// the owning CPU's comparator.
@_semantics("tarwin.context.any")
public func withdrawKernelSchedulerDeadlineSourcesAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  clock: SystemClocks, hardware: inout Hardware
) -> DeepTimerReplanResult<Bool> {
  guard sources.isValid(in: lane) else {
    return DeepTimerReplanResult(mutation: false, comparator: nil)
  }
  guard lane.unregisterDeadlineSource(sources.sleepTimer.key) else {
    return DeepTimerReplanResult(mutation: false, comparator: nil)
  }
  return lane.unregisterDeadlineSourceAndReplan(
    sources.execution.key, clock: clock, hardware: &hardware)
}

/// Interrupt-safe owning-CPU form of two-source withdrawal. The exact ticket
/// covers validation, both removals and the one comparator repair and is
/// restored once on every outcome.
// Invariant: as the unmasked form.
@_semantics("tarwin.context.any")
public func withdrawKernelSchedulerDeadlineSourcesAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  clock: SystemClocks, hardware: inout Hardware,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepTimerReplanResult<Bool> {
  let ticket = mask()
  defer { restore(ticket) }
  return withdrawKernelSchedulerDeadlineSourcesAndReplan(
    lane: &lane, sources: sources, clock: clock, hardware: &hardware)
}

/// Foreign-CPU form of two-source withdrawal. Both registrations are
/// validated before either removal, and exact post-removal center evidence is
/// sampled once after the execution source is gone. Only the lane owner may
/// consume that evidence by writing its architectural comparator.
// Invariant: as `DeepTimerLane.unregisterDeadlineSourceAndRemoteNeed`.
@_semantics("tarwin.context.any")
public func withdrawKernelSchedulerDeadlineSourcesAndRemoteNeed(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard sources.isValid(in: lane) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  guard lane.unregisterDeadlineSource(sources.sleepTimer.key) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return lane.unregisterDeadlineSourceAndRemoteNeed(
    sources.execution.key, clock: clock, counter: counter)
}

/// Evacuation-gated owning-CPU withdrawal of both scheduler sources. Exact
/// empty-processor evidence is required before either registration can be
/// removed; a partial scan or remaining timer keeps both publications alive.
// Invariant: as `withdrawKernelSchedulerDeadlineSourcesAndReplan`.
@_semantics("tarwin.context.any")
public func withdrawEvacuatedKernelSchedulerDeadlineSourcesAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  evacuation: KernelSchedulerEvacuation, clock: SystemClocks,
  hardware: inout Hardware
) -> DeepTimerReplanResult<Bool> {
  guard kernelSchedulerEvacuationEmptiedProcessor(evacuation) else {
    return DeepTimerReplanResult(mutation: false, comparator: nil)
  }
  return withdrawKernelSchedulerDeadlineSourcesAndReplan(
    lane: &lane, sources: sources, clock: clock, hardware: &hardware)
}

/// Evacuation-gated foreign-CPU withdrawal of both scheduler sources. The
/// outgoing processor's queue must be empty and its resident scan complete
/// before hotplug disconnects either projection from the lane.
// Invariant: as `withdrawKernelSchedulerDeadlineSourcesAndRemoteNeed`.
@_semantics("tarwin.context.any")
public func withdrawEvacuatedKernelSchedulerDeadlineSourcesAndRemoteNeed(
  lane: inout DeepTimerLane, sources: KernelSchedulerDeepDeadlineSources,
  evacuation: KernelSchedulerEvacuation, clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard kernelSchedulerEvacuationEmptiedProcessor(evacuation) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return withdrawKernelSchedulerDeadlineSourcesAndRemoteNeed(
    lane: &lane, sources: sources, clock: clock, counter: counter)
}
