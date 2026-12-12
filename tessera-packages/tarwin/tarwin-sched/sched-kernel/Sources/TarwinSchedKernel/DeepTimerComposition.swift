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

/// The scheduler-source identity token of one processor's deep lane. The
/// high bit reserves the kernel-scheduler namespace from the small queue
/// identities used by timer lanes, while the low bits are the same nonzero
/// processor identity `KernelScheduler.compose` gives the processor's run
/// queue and sleep-timer queue. A scheduler source is not merely that sleep
/// queue — it also carries slice and cluster-pass wake evidence — so its
/// token is this distinct stable identity rather than the queue identity
/// itself.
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

  /// Whether `queue` is the exact Monotonic sleep-timer queue whose wake
  /// evidence this processor's coalesced scheduler source carries. The
  /// scheduler token deliberately is not the queue identity — the source
  /// also carries slice and cluster-pass evidence — so positive ownership is
  /// the defined high-bit composition of that queue's nonzero construction
  /// identity, not the generic system-clock equality rule. Validation is
  /// constant-time and happens before queue mutation or draining: a wrong
  /// queue, wrong clock meaning, system-wake-capable queue, dead registration
  /// or unrelated same-domain scheduler token is never allowed to move timers
  /// and then be published as though it were the registered owner.
  @_semantics("tarwin.context.any")
  public func ownsSleepQueue(
    _ queue: borrowing OneShotTimers, in lane: borrowing DeepTimerLane
  ) -> Bool {
    guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu) else { return false }
    return queue.queueIdentity == identity
      && queue.timerDomain == .monotonic
      && !queue.acceptsWakeSources
      && token == (UInt64(1) << 63) | identity
      && isValid(in: lane)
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
