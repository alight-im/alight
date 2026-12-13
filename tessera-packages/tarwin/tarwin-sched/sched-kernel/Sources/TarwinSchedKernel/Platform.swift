import TarwinSched
import TarwinSchedEnergy
import TarwinTime
import TarwinTimeDeep

/// What the scheduler keeps in each thread. The thread's owner embeds one in
/// the thread and never writes it; everything in it is read and written
/// under the scheduler lock.
public struct KernelSchedulerThread {
  /// The processor whose run queue holds the thread, or -1 before the
  /// scheduler has admitted the thread to one. The owner embeds this record
  /// in the thread object before admission, so processor zero cannot double
  /// as the not-yet-resident state.
  public internal(set) var resident: Int
  /// The timer that ends the thread's sleep, while it sleeps to a deadline,
  /// the deadline it was armed for, and the processor whose timer queue holds
  /// it. The deadline is kept because the timer may fire late inside its
  /// slack: section 12.11 measures the wake from when it was owed, not from
  /// the late interrupt that drained it. If cancellation is refused because
  /// positive queue ownership evidence is absent, all three remain intact
  /// after the sleep ends: they are the exact evidence of the queue entry
  /// that was not mutated, not authorization to treat the timer as already
  /// cancelled.
  var sleepTimer: TimerKey?
  var sleepDeadline: UInt64
  var sleepCPU: Int
  /// The timer is the deadline of a direct operation (`direct`), not of a
  /// sleep: when it fires the platform is asked to end the wait.
  var directWait: Bool
  /// Why the thread runs again after a direct operation that gave its
  /// processor away.
  var directEnd: KernelDirectEnd

  @_semantics("tarwin.context.any")
  public init() {
    resident = -1
    sleepTimer = nil
    sleepDeadline = .max
    sleepCPU = 0
    directWait = false
    directEnd = .resumed
  }
}

/// An invariant of the composition that did not hold. Each is a kernel
/// fault: the scheduler cannot continue on state it cannot trust.
public enum KernelSchedulerFault: UInt8, Equatable, Sendable {
  /// The counter gave a time the clocks cannot represent.
  case clockUnreadable = 1
  /// A processor's preemption window was opened or closed out of order.
  case preemptionWindow
  /// The processor's timer refused a deadline or could not be turned off.
  case timerRefused
  /// A timer's wake time cannot be expressed on the processor's timer.
  case timerUnrepresentable
  /// A reschedule interrupt could not be sent.
  case rescheduleRefused
  /// A thread the run queue no longer has ran on after it was removed.
  case removedThreadResumed
  /// A thread the run queues hold has no record.
  case threadRecordMissing
  /// Scheduler code was entered somewhere that executes for no processor.
  case processorMissing
  /// The architecture could not complete the register switch it selected.
  case contextSwitchRefused
  /// The architecture refused to defer preemption work onto the interrupted
  /// thread's own stack.
  case threadWorkRefused
  /// Machine facts needed to compose a processor boundary contradict one
  /// another or are missing.
  case machineCompositionInvalid
}

/// What programming the processor's wake source did. `programmed` carries
/// the earliest wake evidence in Monotonic nanoseconds for idle prediction,
/// or nil when no concrete or uncertain source needs one. `unavailable` means
/// a live wake could not be represented, and `refused` means the comparator
/// or deadline-center composition refused the required program.
public enum KernelSchedulerWakeResult: Equatable, Sendable {
  case programmed(UInt64?)
  case unavailable
  case refused
}

/// The scheduler's wake evidence before it is folded for a direct
/// comparator. `execution` is the run-queue slice end and cluster-pass
/// evidence; `sleepTimers` is the exact projection of the processor's
/// Monotonic thread-sleep queue. Deep deadline-center compositions publish
/// these as independent registrations so the sleep queue satisfies the
/// system-clock key/queue identity rule and migration can update its exact
/// projection without moving scheduling-event evidence. `combined` preserves
/// the direct-comparator composition, which has one architectural deadline
/// and no per-source center state.
public struct KernelSchedulerWakeSources: Equatable, Sendable {
  public let execution: SchedulerWakeProgramming
  public let sleepTimers: SchedulerWakeProgramming
  public let combined: SchedulerWakeProgramming

  @_semantics("tarwin.context.any")
  public init(
    execution: SchedulerWakeProgramming, sleepTimers: SchedulerWakeProgramming
  ) {
    self.execution = execution
    self.sleepTimers = sleepTimers
    switch (execution, sleepTimers) {
    case (.unavailable, _), (_, .unavailable):
      combined = .unavailable
    case (.none, .none):
      combined = .none
    case (.none, .atMonotonic(let timer)), (.atMonotonic(let timer), .none):
      combined = .atMonotonic(timer)
    case (.atMonotonic(let event), .atMonotonic(let timer)):
      combined = .atMonotonic(min(event, timer))
    }
  }

  @_semantics("tarwin.context.any")
  public init(
    schedulerSliceEnd: UInt64?, timerWake: TimerWakePlan, at now: SystemTime
  ) {
    let execution: SchedulerWakeProgramming
    if let schedulerSliceEnd {
      execution = .atMonotonic(schedulerSliceEnd)
    } else {
      execution = .none
    }
    self.init(
      execution: execution,
      sleepTimers: monotonicWakeProgramming(timerWake, at: now))
  }
}

/// Move a bounded batch between two scheduler sleep queues in a
/// direct-comparator composition. This is the same exact earliest-first
/// ownership transfer the deep system-clock migration adapter performs,
/// without center publications or remote comparator evidence because the
/// direct composition has neither. Validation still proves both exact
/// nonzero processor queue construction identities before destructive export.
// Invariant: writes at most `output.count` entries. The caller vouches the
// output is writable and serializes both distinct queues together.
@_semantics("tarwin.context.any")
public func migrateKernelSchedulerSleepTimerQueueBatchDirect(
  from sourceCPU: Int, to destinationCPU: Int,
  sourceQueue: inout OneShotTimers, destinationQueue: inout OneShotTimers,
  output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
) -> DeepSystemClockMigrationRemote {
  guard let sourceIdentity = kernelSchedulerSleepQueueIdentity(on: sourceCPU),
    let destinationIdentity = kernelSchedulerSleepQueueIdentity(on: destinationCPU),
    sourceCPU != destinationCPU,
    sourceQueue.queueIdentity == sourceIdentity,
    destinationQueue.queueIdentity == destinationIdentity,
    sourceQueue.timerDomain == .monotonic,
    destinationQueue.timerDomain == .monotonic,
    !sourceQueue.acceptsWakeSources,
    !destinationQueue.acceptsWakeSources
  else {
    return DeepSystemClockMigrationRemote(
      batch: DeepTimerMigrationBatch(
        moved: 0, remaining: sourceQueue.count, refused: true),
      sourceNeed: nil, destinationNeed: nil)
  }

  var written = 0
  var refused = false
  migration: while written < output.count {
    guard let preview = sourceQueue.peekEarliestForMigration() else { break migration }
    guard destinationQueue.canAcceptMigration(preview, from: sourceQueue) else {
      refused = true
      break migration
    }
    guard let record = sourceQueue.takeEarliestForMigration(),
      let migrated = destinationQueue.armMigrated(record, from: sourceQueue)
    else {
      refused = true
      break migration
    }
    unsafe output[written] = DeepTimerMigrationEntry(
      domain: .monotonic, cookie: record.cookie,
      source: DeepTimerKey(domain: .monotonic, timer: record.key),
      destination: DeepTimerKey(domain: .monotonic, timer: migrated))
    written += 1
  }
  return DeepSystemClockMigrationRemote(
    batch: DeepTimerMigrationBatch(
      moved: written, remaining: sourceQueue.count, refused: refused),
    sourceNeed: nil, destinationNeed: nil)
}

/// The scheduler mutation inside one job-reservation transaction, and
/// whether that mutation committed. The platform commits the job-side
/// replacement only for `commit`; a refused scheduler mutation publishes no
/// job-accounting change either.
public struct KernelDeadlineReservationMutationResult: Equatable, Sendable {
  public let outcome: SchedulerDeadlineMutationOutcome
  public let commit: Bool

  @_semantics("tarwin.context.any")
  public init(outcome: SchedulerDeadlineMutationOutcome, commit: Bool) {
    self.outcome = outcome
    self.commit = commit
  }
}

/// The boundary under the scheduler: one processor's counter, interrupt
/// mask, timer and register switch, the interrupt that tells another
/// processor its run queue changed, and the scheduler's record in each
/// thread. Every operation is called with interrupts masked unless it says
/// otherwise.
public protocol KernelSchedulerPlatform {
  /// The run queue's machine boundary on this architecture.
  associatedtype Machine: SchedulerMachine & ~Copyable

  /// The counter the clocks were made over.
  @_semantics("tarwin.context.any")
  static func counterTicks() -> UInt64

  /// Mask interrupts on this processor; the result restores the state
  /// before. Called in any interrupt state.
  @_semantics("tarwin.context.any")
  static func maskInterrupts() -> UInt64

  /// Called in any interrupt state.
  @_semantics("tarwin.context.any")
  static func restoreInterrupts(_ state: UInt64)

  @_semantics("tarwin.context.any")
  static func enableInterrupts()

  /// The processor the caller is on.
  @_semantics("tarwin.context.any")
  static func currentCPU() -> Int

  /// Program this processor's one-shot timer for a Monotonic time, or turn
  /// it off. False when the timer cannot do it. A composition that programs
  /// through `programWake` still supplies this for the default direct
  /// implementation.
  @_semantics("tarwin.context.any")
  static func setDeadline(_ monotonic: UInt64?) -> Bool

  /// Publish or program this processor's wake after the scheduler-owned
  /// windows changed. `schedulerWake` separates run-queue slice and
  /// cluster-pass evidence from the exact thread-sleep queue projection.
  /// Timer objects are deliberately outside both values: a deep timekeeping
  /// composition keeps them as their own deadline source, while the default
  /// implementation queries them itself and preserves the direct-comparator
  /// composition by folding them with `schedulerWake.combined` and calling
  /// `setDeadline`.
  @_semantics("tarwin.context.any")
  static func programWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult

  /// Publish this processor's wake during a split deep-comparator interrupt.
  /// The final comparator write belongs to the interrupt's finish operation,
  /// so a deadline-center implementation publishes the scheduler source and
  /// computes idle evidence without programming hardware. Compositions with
  /// no split interrupt use the normal programming path.
  @_semantics("tarwin.context.any")
  static func publishWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult

  /// Positive ownership evidence for mutating or draining the sleep-timer
  /// queue of `cpu`. Deep deadline-center compositions validate the exact
  /// queue construction identity against the live scheduler registration
  /// before the queue changes; direct-comparator compositions have no
  /// registration identity and use the default construction-identity check.
  /// False is pre-mutation refusal evidence: no arm, cancellation,
  /// expiration drain or ownership transfer may touch the queue.
  @_semantics("tarwin.context.any")
  static func sleepTimerQueueMutationOwned(
    on cpu: Int, queue: borrowing OneShotTimers
  ) -> Bool

  /// Arm one exact sleep timer and, in a deep composition, republish its
  /// queue projection and repair the owning processor's comparator in the
  /// same serialized mutation. `clock` and `counter` are one sample pair:
  /// the queue's arm instant and the center projection never come from two
  /// different counter reads. Nil is ownership or arming refusal; the exact
  /// capacity/generation reason remains the queue's bounded evidence. The
  /// direct-comparator default performs the same queue mutation after exact
  /// construction-identity validation and leaves programming to the
  /// scheduler's following settle, which is the one direct comparator edge.
  // Invariant: the queue and its lane are serialized together. The scheduler
  // holds its lock and interrupt mask across this call.
  @_semantics("tarwin.context.any")
  static func armSleepTimerAndRepair(
    on cpu: Int, queue: inout OneShotTimers,
    deadline: UInt64, tolerance: TimerTolerance, slack: UInt64?, cookie: UInt64,
    clock: SystemClocks, counter: UInt64
  ) -> TimerKey?

  /// Cancel one exact sleep timer. A deep owner-local mutation republishes
  /// and repairs its comparator before returning; a deep foreign mutation
  /// republishes and carries exact owner-kick evidence in `need`. A nil outer
  /// result is ownership/composition refusal before mutation. A non-nil false
  /// mutation means the key was already absent. Direct compositions carry no
  /// center evidence, so `need` is nil and foreign callers keep the
  /// conservative scheduler interrupt.
  // Invariant: as `armSleepTimerAndRepair`.
  @_semantics("tarwin.context.any")
  static func cancelSleepTimerAndRemoteNeed(
    on cpu: Int, queue: inout OneShotTimers, _ key: TimerKey,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>?

  /// Drain due sleep-timer expirations in deadline order into caller storage
  /// and republish the exact post-drain projection when at least one timer is
  /// drained. This hook never writes the architectural comparator itself:
  /// split service leaves that to the lane finish pass, while unsplit service
  /// reaches the scheduler's normal settle after the bounded batch. Nil is
  /// ownership/composition refusal before draining; zero is valid evidence
  /// that no expiration is due or the clock sample cannot be represented.
  // Invariant: writes at most `output.count` entries. The caller vouches the
  // output is writable and serializes queue and lane together.
  @_semantics("tarwin.context.any")
  static func drainSleepTimerExpirationsAndPublish(
    on cpu: Int, queue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int?

  /// Move one bounded batch of exact sleep-timer ownership from one
  /// processor's queue to another's. Deep deadline-center compositions use
  /// the typed system-clock migration adapter: both key/queue identities are
  /// validated before destructive export, both exact queue projections are
  /// republished inside the same serialized operation, an executing source or
  /// destination owner repairs its own comparator before returning, and
  /// remote comparator evidence is returned for the owners. Direct
  /// compositions use the same earliest-first queue transfer without center
  /// evidence. The scheduler holds its lock and interrupt mask across this
  /// operation, so batch publication and any owner kick it sends cannot be
  /// reordered.
  // Invariant: writes at most `output.count` entries. The caller vouches the
  // output is writable and that the two queue objects are distinct.
  @_semantics("tarwin.context.any")
  static func migrateSleepTimerQueueBatch(
    from sourceCPU: Int, to destinationCPU: Int,
    sourceQueue: inout OneShotTimers, destinationQueue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockMigrationRemote

  /// Withdraw an evacuated processor's scheduler registration on that
  /// processor and repair its comparator in the same serialized deep-lane
  /// operation. The scheduler invokes this only under its lock, which is the
  /// serialization domain of scheduler-source publication. Nil means the
  /// platform composed no lane or the stored key no longer proves scheduler
  /// identity; the direct-comparator default has no registration to remove.
  @_semantics("tarwin.context.any")
  static func withdrawEvacuatedDeepTimerSchedulerOnOwner(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation, clock: SystemClocks
  ) -> DeepTimerReplanResult<Bool>?

  /// Foreign-CPU form of evacuated scheduler withdrawal. The platform cannot
  /// write the absent owner's architectural comparator and therefore returns
  /// the exact center evidence sampled inside the same serialized lane
  /// operation. The scheduler invokes it under the same lock as scheduler
  /// publication.
  @_semantics("tarwin.context.any")
  static func withdrawEvacuatedDeepTimerSchedulerFromRemote(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>?

  /// Restore a processor's two scheduler registrations after the CPU-offline
  /// transition that withdrew them, discarding comparator belief hardware may
  /// have lost while off. The execution and exact sleep-queue projections are
  /// one replacement pair: returning only the execution key would hide whether
  /// the sleep ownership projection exists. Called under the scheduler lock
  /// before the CPU is made visible to placement again.
  @_semantics("tarwin.context.any")
  static func restoreDeepTimerScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineSources?

  /// Switch this processor's registers from one thread to another; thread
  /// zero is the processor's idle context. Returns in the context of
  /// `from`, on whichever processor next switches to it.
  @_semantics("tarwin.context.any")
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int)

  /// Publish architecturally private idle-work evidence to another processor
  /// before its reschedule interrupt is sent. This hook exists for mechanisms
  /// such as x64 MONITOR/MWAIT whose monitored wake word must move before the
  /// interrupt request: the word can end the wait early, while the interrupt
  /// remains the architectural wake that every idle fallback relies on. It is
  /// called under the scheduler lock only when scheduler-visible work or
  /// ordering is being published to `cpu`; it must be one bounded machine
  /// publication, never a scan, allocation or sleeping operation. The default
  /// is no architecture-private evidence.
  @_semantics("tarwin.context.any")
  static func publishThreadWork(to cpu: Int)

  /// Send the reschedule interrupt to another processor, whose handler asks
  /// for `KernelScheduler.interruptThreadWork` on its way out.
  @_semantics("tarwin.context.any")
  static func sendReschedule(to cpu: Int) -> Bool

  /// Send the architecture's remote-call interrupt to another processor.
  /// The interrupt is only transport for a pinned `KernelRemoteCallQueue`;
  /// it carries no scheduler run-queue meaning. False means the machine did
  /// not accept the bounded send. Compositions that do not use remote calls
  /// keep the default refusal.
  @_semantics("tarwin.context.any")
  static func sendRemoteCall(to cpu: Int) -> Bool

  /// Disarm this processor's deep deadline comparator on that processor
  /// itself, updating any lane comparator belief in the same bounded
  /// operation. Remote-call hotplug quiescence invokes this on the owner
  /// with interrupts masked, often on an exception stack, so the hook must
  /// never allocate, sleep, take the scheduler lock or switch threads. A
  /// deep deadline-center composition must implement it; the default stops
  /// as machine-composition corruption rather than silently leaving either
  /// hardware or lane state armed.
  @_semantics("tarwin.context.any")
  static func quiesceDeepTimerComparatorOnOwner(_ cpu: Int)

  /// The processor's pause in a spin loop. Called in any interrupt state.
  @_semantics("tarwin.context.any")
  static func spinHint()

  /// One bounded waiting step while this processor waits for `cpu` to leave
  /// a scheduler-owned machine state. `spins` is the number of architectural
  /// fallback pauses already spent in this wait. A paravirtual composition
  /// uses positive host evidence here: when the holder virtual CPU is
  /// preempted it yields toward that CPU instead of burning the runner-up
  /// time section 23.7 makes visible. The default is the ordinary
  /// architectural pause; the hook remains bounded, allocation-free and
  /// non-sleeping in every composition.
  @_semantics("tarwin.context.any")
  static func spinWait(on cpu: Int, spins: UInt32)

  /// Prepare architecture-private idle wake evidence before the scheduler
  /// decides whether this processor has work. This hook exists for mechanisms
  /// such as x64 MONITOR/MWAIT whose expected wake-word value must be read
  /// before the no-work decision, not after it. It is called under the
  /// scheduler lock and must be a bounded machine-state observation, never a
  /// scan or allocation. The default is no observation.
  @_semantics("tarwin.context.any")
  static func prepareIdleWait(on cpu: Int)

  /// Wait for an interrupt with interrupts masked; a pending interrupt ends
  /// the wait without being taken. This is the processor's shallowest idle
  /// state, the one a machine with no others has.
  @_semantics("tarwin.context.any")
  static func waitForInterrupt()

  /// The idle states of a processor, as the firmware model describes them
  /// (section 12.7 rule 2). Empty on a machine whose only idle state is
  /// `waitForInterrupt()`.
  @_semantics("tarwin.context.any")
  static func idleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState>

  /// The wake-up latency each scheduling class tolerates of an idle
  /// processor that holds one of its threads.
  @_semantics("tarwin.context.any")
  static var idleLatencyPolicy: IdleLatencyPolicy { get }

  /// Wait for an interrupt, as `waitForInterrupt()` does, in the idle state
  /// the governor chose: `plan.state` indexes `idleStates(on:)`, and is nil
  /// when none of them fits the predicted idle time and the latency the
  /// processor's threads tolerate, which leaves the shallowest wait. The
  /// processor's timer is already programmed for `plan.wakeAt`.
  @_semantics("tarwin.context.any")
  static func waitForInterrupt(plan: IdleGovernorPlan)

  /// A cluster's operating points and the boost each class adds to its
  /// demand (section 12.7 rule 1), or nil for a cluster whose frequency the
  /// kernel does not drive. Asked at a frequency pass, after
  /// `KernelScheduler.reviewFrequency` said the cluster has them.
  @_semantics("tarwin.context.any")
  static func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain?

  /// The frequency thermal policy allows the cluster now (section 26.4).
  @_semantics("tarwin.context.any")
  static func thermalCeilingHz(cluster: UInt32) -> UInt64

  /// What the work intervals with threads on the cluster demand of it now,
  /// in parts per billion of its capacity (sections 12.4 and 12.7 rule 1).
  /// Called under the scheduler lock. The exact answer is proportional to
  /// the intervals actually active and their membership, never to inactive
  /// objects or to membership multiplied by the cluster's width; an owner
  /// with serialized active intervals uses
  /// `KernelScheduler.maximumWorkIntervalFrequencyDemandLocked` rather than
  /// rediscovering residency through the CPUs.
  @_semantics("tarwin.context.any")
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32

  /// Ask the cluster's hardware for exactly `hz`, one of its operating
  /// points. The Monotonic time from which it runs there, or nil when the
  /// hardware refuses. Called under the scheduler lock.
  @_semantics("tarwin.context.any")
  static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64?

  /// Apply any performance request pending on this processor and report the
  /// certified control-point frequency whose accepted write this call newly
  /// observed, or nil when no frequency boundary was crossed. The scheduler
  /// invokes this on the owning CPU itself at the start of its serialized
  /// passes, including the catch-up after a reschedule interrupt and the
  /// first pass after idle. This is where coordinated frequency hardware
  /// performs the per-CPU write/observation split of section 26.5: only the
  /// owning CPU may close its own old-rate energy interval. The hook is
  /// bounded, allocation-free and non-sleeping, and must not re-enter the
  /// scheduler. Each call consumes at most one boundary; implementations
  /// without coordinated pending frequency requests use the default
  /// no-boundary answer.
  @_semantics("tarwin.context.any")
  static func applyPendingFrequency(on cpu: Int) -> UInt64?

  /// Apply pending frequency work on this processor and invoke `report`
  /// once for every certified control-point boundary newly crossed, in the
  /// order the CPU crossed it. Coordinated hardware can catch up through
  /// several published requests in one pass; collapsing them to the newest
  /// frequency would skip exact section 26.5 accounting boundaries, so this
  /// reporting form is the one the scheduler drains. The implementation is
  /// bounded, allocation-free and non-sleeping and must not re-enter the
  /// scheduler. The default adapts the single-boundary hook for platforms
  /// whose hardware can cross at most one boundary in one pass.
  @_semantics("tarwin.context.any")
  static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void)

  /// The scheduler's record in a thread, or nil for a thread that does not
  /// exist. The record stays where it is while the run queues hold the
  /// thread.
  @_semantics("tarwin.context.any")
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>?

  /// What placement must know of a thread: its job, the processor features
  /// it needs, its demand and its job's reservation figures. The job total
  /// excludes that thread's present reservation, because replacement and
  /// migration admission must not charge the same reservation twice.
  @_semantics("tarwin.context.any")
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement

  /// Run one scheduler deadline mutation inside the job object's reservation
  /// transaction. `oldPpb` is the reservation the thread already holds (zero
  /// for admission) and `newPpb` is the reservation it will hold (zero for
  /// revocation or teardown). The implementation validates that exact
  /// replacement against the job's aggregate and inherited caps, invokes
  /// `mutation` exactly once while the job-side serialization that makes the
  /// validation true is still held, commits the job-side replacement only
  /// when the mutation result says the scheduler committed, and returns the
  /// mutation's outcome. It returns nil only when it refused before invoking
  /// the mutation.
  ///
  /// This is the atomic cross-package edge of section 12.3 rule 3. Neither
  /// half may become visible without the other: the scheduler invokes this
  /// under the scheduler lock, while the platform/job owner keeps the job
  /// accounting serialization across validation, scheduler mutation and
  /// commit. That owner must never enter the scheduler while already holding
  /// its reservation serialization: the only valid order is scheduler lock,
  /// then job serialization inside this hook. `JobReservationLedger.transact`
  /// is the portable fixed-memory accounting implementation an owner can use
  /// inside that serialization. The default is fail-closed because silently
  /// succeeding would admit realtime capacity without charging the job.
  @_semantics("tarwin.context.any")
  static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome?

  /// Exact normalized performance-state evidence for `cpu` at one wake or
  /// balancing demand, evaluated under the cluster's current thermal ceiling.
  /// Nil means the CPU has no modelled table and the placement summary in
  /// `KernelSchedulerCPU` remains its evidence. The implementation must be
  /// bounded and allocation-free; its invocations inside the scheduler lock
  /// are proportional to examined placement classes, never to CPU count.
  @_semantics("tarwin.context.any")
  static func wakeEnergyEvaluation(cpu: Int, demandPpb: UInt32) -> SchedulerWakeEnergyEvaluation?

  /// The same evaluation with the complete effective ceiling of every
  /// cluster supplied by the scheduler. That ceiling is the lower of the
  /// platform's dynamic ceiling and any persistent pressure reaction the
  /// scheduler itself is enforcing. Implementations with normalized
  /// performance-state tables override this form; the default adapts the
  /// older hook, which knows only the platform ceiling.
  @_semantics("tarwin.context.any")
  static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation?

  /// The scheduler has taken `thread` out of its run queues for good. A
  /// composition with WorkInterval objects forwards this to their space's
  /// `threadExited`, so the thread leaves the interval it was in before any
  /// later boost application can fail on it. Called under the scheduler lock.
  @_semantics("tarwin.context.any")
  static func workIntervalThreadExited(_ thread: UInt64)

  /// A window in which the processor could not be preempted has ended
  /// (section 12.9). The trace records it.
  @_semantics("tarwin.context.any")
  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int)

  /// The timer objects whose deadlines this processor's timer carries: the
  /// earliest instant one of them needs the processor at.
  @_semantics("tarwin.context.any")
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan

  /// Fire the timer objects of this processor that are due. Called under
  /// the scheduler lock on the interrupted thread's stack; what it wakes it
  /// wakes with `KernelScheduler.wakeLocked`. It fires a bounded number in
  /// one call, as the scheduler does with its own sleepers, and leaves the
  /// rest due: `timerObjectsWake` then names the present and the processor
  /// takes its timer again at once, in a new window (section 12.9).
  @_semantics("tarwin.context.any")
  static func fireTimerObjects(on cpu: Int, at now: SystemTime)

  /// The target meter `SchedulerTargetMachine` writes on this processor, or
  /// nil when the composition does not measure section 12.11 there. The
  /// meter is read under the same scheduler lock its machine writes it in.
  @_semantics("tarwin.context.any")
  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter?

  /// The deadline of a direct operation passed while `thread` was off its
  /// processor (section 16.4): it is parked for a service, or its scheduling
  /// context is lent. Called on the processor the thread gave away, with
  /// interrupts masked and no scheduler lock held, so the owner of the wait
  /// may take its own locks. It ends the wait through `queue`, with
  /// `withdraw(_:now:end:)` or `revoke(_:now:end:)` and `.deadline`; when it
  /// does neither, the thread waits on with no deadline.
  @_semantics("tarwin.context.any")
  static func directWaitExpired(_ thread: UInt64, on queue: inout KernelDirectCPU<Self>)

  /// The open process-energy account of the donation-owning scheduling
  /// subject `thread`, or nil for a kernel thread and for a composition with
  /// no process-energy accounts. Called on the accounting CPU under the
  /// scheduler lock from `SchedulerEnergyAccountingMachine`; the lookup must
  /// be constant-time object evidence, never a scan.
  @_semantics("tarwin.context.any")
  static func energyAccount(thread: UInt64) -> SchedulerEnergyAccount?

  /// The frequency one CPU is using for process-energy attribution. The
  /// exact accepted-write hook is authoritative at a boundary; this hook
  /// supplies the initial or externally observed current frequency when a
  /// run opens. A frequency absent from the certified model is unmodelled
  /// evidence; zero is valid only while no process account is bound.
  @_semantics("tarwin.context.any")
  static func energyFrequencyHz(on cpu: Int) -> UInt64

  /// Have this processor take `KernelScheduler.interruptThreadWork` as soon
  /// as it can be interrupted: a class changed in its run queue at a point
  /// where the caller could not switch threads (section 12.2 rule 3).
  @_semantics("tarwin.context.any")
  static func requestThreadWork()

  /// Stop the kernel on a broken invariant.
  @_semantics("tarwin.context.any")
  static func fault(_ fault: KernelSchedulerFault) -> Never
}

extension KernelSchedulerPlatform {
  @_semantics("tarwin.context.any")
  public static func programWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    let objectWake = monotonicWakeProgramming(timerObjectsWake(on: cpu, at: now), at: now)
    let combinedWake = schedulerWake.combined
    var schedulerDeadline: UInt64?
    var objectDeadline: UInt64?
    if case .atMonotonic(let deadline) = combinedWake { schedulerDeadline = deadline }
    if case .atMonotonic(let deadline) = objectWake { objectDeadline = deadline }
    if combinedWake == .unavailable || objectWake == .unavailable { return .unavailable }
    let programmed: UInt64?
    switch (schedulerDeadline, objectDeadline) {
    case (nil, nil): programmed = nil
    case (let a?, nil): programmed = a
    case (nil, let b?): programmed = b
    case (let a?, let b?): programmed = min(a, b)
    }
    guard setDeadline(programmed) else { return .refused }
    return .programmed(programmed)
  }

  /// A direct-comparator composition has no separate publication state, so
  /// its publication-only form is exactly its normal program.
  @_semantics("tarwin.context.any")
  public static func publishWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    programWake(on: cpu, schedulerWake: schedulerWake, at: now)
  }

  /// A direct-comparator composition owns the queue inside the scheduler's
  /// own storage and has no deadline-center registration whose token could
  /// be confused with another same-domain owner. It still proves the queue's
  /// exact processor construction identity before mutation. Deep
  /// compositions override this with exact key/queue ownership evidence.
  @_semantics("tarwin.context.any")
  public static func sleepTimerQueueMutationOwned(
    on cpu: Int, queue: borrowing OneShotTimers
  ) -> Bool {
    guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu) else { return false }
    return queue.queueIdentity == identity && queue.timerDomain == .monotonic
      && !queue.acceptsWakeSources
  }

  /// Direct-comparator sleep-timer arm. Exact ownership validation happens
  /// before mutation; the scheduler's following settle programs the one
  /// architectural comparator from the post-mutation queue.
  @_semantics("tarwin.context.any")
  public static func armSleepTimerAndRepair(
    on cpu: Int, queue: inout OneShotTimers,
    deadline: UInt64, tolerance: TimerTolerance, slack: UInt64?, cookie: UInt64,
    clock: SystemClocks, counter: UInt64
  ) -> TimerKey? {
    guard Self.sleepTimerQueueMutationOwned(on: cpu, queue: queue),
      let now = clock.read(counter: counter)
    else { return nil }
    return queue.arm(
      deadline: deadline, at: now, tolerance: tolerance, slack: slack, cookie: cookie)
  }

  /// Direct-comparator cancellation has no center projection or remote need.
  /// The nil-need result is deliberately conservative for a foreign owner:
  /// the scheduler still sends its ordinary interrupt, while owner-local
  /// cancellation reaches the same comparator through the following settle.
  @_semantics("tarwin.context.any")
  public static func cancelSleepTimerAndRemoteNeed(
    on cpu: Int, queue: inout OneShotTimers, _ key: TimerKey,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? {
    guard Self.sleepTimerQueueMutationOwned(on: cpu, queue: queue) else { return nil }
    return DeepTimerRemoteResult(mutation: queue.cancel(key), need: nil)
  }

  /// Direct-comparator expiration draining is exact queue mutation after the
  /// same ownership proof. There is no projection to publish; the scheduler's
  /// post-batch settle performs the one comparator repair.
  @_semantics("tarwin.context.any")
  public static func drainSleepTimerExpirationsAndPublish(
    on cpu: Int, queue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard Self.sleepTimerQueueMutationOwned(on: cpu, queue: queue) else { return nil }
    guard let now = clock.read(counter: counter) else { return 0 }
    return unsafe queue.takeExpirationBatch(at: now, into: output)
  }

  /// Direct-comparator migration uses exact construction-identity validation
  /// and earliest-first queue transfer. It has no lane projections or remote
  /// comparator needs to publish.
  @_semantics("tarwin.context.any")
  public static func migrateSleepTimerQueueBatch(
    from sourceCPU: Int, to destinationCPU: Int,
    sourceQueue: inout OneShotTimers, destinationQueue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockMigrationRemote {
    guard Self.sleepTimerQueueMutationOwned(on: sourceCPU, queue: sourceQueue),
      Self.sleepTimerQueueMutationOwned(on: destinationCPU, queue: destinationQueue)
    else {
      return DeepSystemClockMigrationRemote(
        batch: DeepTimerMigrationBatch(
          moved: 0, remaining: sourceQueue.count, refused: true),
        sourceNeed: nil, destinationNeed: nil)
    }
    return migrateKernelSchedulerSleepTimerQueueBatchDirect(
      from: sourceCPU, to: destinationCPU,
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      output: output)
  }

  /// A direct-comparator composition has no deadline-center registration
  /// whose ownership must move through hotplug.
  @_semantics("tarwin.context.any")
  public static func withdrawEvacuatedDeepTimerSchedulerOnOwner(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation, clock: SystemClocks
  ) -> DeepTimerReplanResult<Bool>? { nil }

  @_semantics("tarwin.context.any")
  public static func withdrawEvacuatedDeepTimerSchedulerFromRemote(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? { nil }

  @_semantics("tarwin.context.any")
  public static func restoreDeepTimerScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineSources? {
    nil
  }

  @_semantics("tarwin.context.any")
  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32
  ) -> SchedulerWakeEnergyEvaluation? { nil }

  @_semantics("tarwin.context.any")
  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    wakeEnergyEvaluation(cpu: cpu, demandPpb: demandPpb)
  }

  /// No platform may accidentally opt out of job accounting: a composition
  /// that does not implement the transaction cannot admit deadline work.
  @_semantics("tarwin.context.any")
  public static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? { nil }

  @_semantics("tarwin.context.any")
  public static func workIntervalThreadExited(_ thread: UInt64) {}

  @_semantics("tarwin.context.any")
  public static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}

  @_semantics("tarwin.context.any")
  public static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }

  @_semantics("tarwin.context.any")
  public static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}

  @_semantics("tarwin.context.any")
  public static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? { nil }

  @_semantics("tarwin.context.any")
  public static func directWaitExpired(_ thread: UInt64, on queue: inout KernelDirectCPU<Self>) {}

  /// The default platform has no process-energy object graph. Compositions
  /// that install the energy machine must override both hooks together.
  @_semantics("tarwin.context.any")
  public static func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? { nil }

  @_semantics("tarwin.context.any")
  public static func energyFrequencyHz(on cpu: Int) -> UInt64 { 0 }

  /// Bare metal and machines without positive paravirtual ownership evidence
  /// keep the architectural fallback. A composition must not treat absent or
  /// unknown host evidence as proof that the holder is running; it merely
  /// gives no basis for a directed yield.
  @_semantics("tarwin.context.any")
  public static func spinWait(on cpu: Int, spins: UInt32) { spinHint() }

  /// The reschedule interrupt, sent to this processor itself.
  @_semantics("tarwin.context.any")
  public static func requestThreadWork() {
    guard sendReschedule(to: currentCPU()) else { fault(.rescheduleRefused) }
  }

  // Invariant: An empty buffer; nothing is read through it.
  @_semantics("tarwin.context.any")
  public static func idleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> {
    unsafe UnsafeBufferPointer(start: nil, count: 0)
  }

  /// No class tolerates any latency: only a state that costs none is taken.
  @_semantics("tarwin.context.any")
  public static var idleLatencyPolicy: IdleLatencyPolicy {
    IdleLatencyPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)
  }

  @_semantics("tarwin.context.any")
  public static func prepareIdleWait(on cpu: Int) {}

  @_semantics("tarwin.context.any")
  public static func publishThreadWork(to cpu: Int) {}

  /// A composition without remote-call transport cannot accept the send;
  /// posting queue evidence remains exact and the caller receives false.
  @_semantics("tarwin.context.any")
  public static func sendRemoteCall(to cpu: Int) -> Bool { false }

  /// A deep lane cannot be quiesced correctly by guessing at its hardware or
  /// comparator belief. Until the platform implements the owner-local hook,
  /// using remote hotplug quiescence is composition corruption.
  @_semantics("tarwin.context.any")
  public static func quiesceDeepTimerComparatorOnOwner(_ cpu: Int) {
    fault(.machineCompositionInvalid)
  }

  @_semantics("tarwin.context.any")
  public static func waitForInterrupt(plan: IdleGovernorPlan) { waitForInterrupt() }

  @_semantics("tarwin.context.any")
  public static func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? { nil }

  @_semantics("tarwin.context.any")
  public static func applyPendingFrequency(on cpu: Int) -> UInt64? { nil }

  /// Drain the single-boundary compatibility hook. A correct implementation
  /// consumes one boundary per non-nil answer, so the sequence terminates
  /// when the CPU has no more accepted writes to observe.
  @_semantics("tarwin.context.any")
  public static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void) {
    while let hz = applyPendingFrequency(on: cpu) {
      report(hz)
    }
  }

  @_semantics("tarwin.context.any")
  public static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }

  @_semantics("tarwin.context.any")
  public static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }

  @_semantics("tarwin.context.any")
  public static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? { nil }
}

/// A cluster's frequency description: the operating points its hardware
/// takes, which outlive the scheduler, and the boost policy of the platform.
@safe
public struct KernelFrequencyDomain {
  public let points: UnsafeBufferPointer<FrequencyPoint>
  public let boost: FrequencyBoostPolicy

  // Invariant: The caller's buffer is kept, not read here; its owner keeps
  // it valid while the scheduler runs.
  @_semantics("tarwin.context.any")
  public init(points: UnsafeBufferPointer<FrequencyPoint>, boost: FrequencyBoostPolicy) {
    unsafe self.points = points
    self.boost = boost
  }
}

/// What the composition is free to tune.
public struct KernelSchedulerPolicy: Equatable, Sendable {
  /// The least time between two passes over a cluster: a round of periodic
  /// balancing (section 12.8) and a frequency pass (section 12.7 rule 1).
  public var clusterPeriodNS: UInt64
  /// Sleepers one interrupt wakes before it lets the processor be
  /// preempted again (section 12.9).
  public var timerBatch: Int
  /// Whether vulnerable hardware threads of one physical core are held to
  /// one job or idle (section 25.8). A platform without the hardening
  /// requirement may clear it; the scheduler never clears it for one.
  public var coreSchedulingRequired: Bool

  @_semantics("tarwin.context.any")
  public init(
    clusterPeriodNS: UInt64 = 8_000_000, timerBatch: Int = 16,
    coreSchedulingRequired: Bool = true
  ) {
    self.clusterPeriodNS = clusterPeriodNS
    self.timerBatch = timerBatch
    self.coreSchedulingRequired = coreSchedulingRequired
  }
}

/// One cluster's periodic work. Read and written under the scheduler lock.
public struct KernelSchedulerCluster {
  /// The cluster as the processors' descriptions name it.
  public let id: UInt32
  /// The cluster's first processor; the others follow through
  /// `KernelSchedulerProcessor.nextInCluster`.
  let firstCPU: Int
  /// When the next pass is due; `never` while the cluster needs none.
  var nextPassAt: UInt64 = KernelSchedulerCluster.never
  var lastPassAt: UInt64
  /// The processor whose timer carries the pass, or -1. It is always one
  /// that runs a thread: an idle processor's timer never carries it.
  var carrier: Int = -1
  /// Whether the platform said the cluster has operating points.
  var governed = false
  /// Whether something a frequency depends on changed since the last pass
  /// that found nothing left to change.
  var frequencyDue = false
  /// The cluster's frequency governor and what its hardware last accepted.
  public internal(set) var frequency = ClusterFrequencyControl()
  /// Whether the last thermal reaction installed a runtime cap on any
  /// scheduler class. Even an unconstrained frequency is not placement
  /// headroom while section 26.4 is restricting the cluster's work.
  var runtimeCapsActive = false
  /// Whether the cluster's scheduler half of a thermal propagation decision
  /// is in force. A propagated decision owns its frequency evidence outside
  /// the scheduler; while this is set, periodic frequency passes must not
  /// reinterpret the scheduler-local request state as fresh headroom
  /// evidence ahead of that owner's refresh.
  public internal(set) var propagatedThermalEnforcement = false
  /// The propagated decision's cluster-wide positive headroom evidence. It
  /// is still conjunctive with every member processor's independent platform
  /// evidence when the placement environment is published.
  public internal(set) var propagatedThermalHeadroom = false
  /// The pressure report and final enforcement rung of the last
  /// pressure-driven thermal reaction, with the ladder and window that gave
  /// its frequency ceiling. These persist because every later periodic
  /// frequency pass must remain under the reaction until a newer pressure
  /// report replaces it; the reaction is not a one-pass event.
  public internal(set) var thermalMeasuredLevel: ThermalPressureLevel?
  public internal(set) var thermalEnforcementLevel: ThermalPressureLevel?
  public internal(set) var thermalLadder: ThermalResponseLadder?
  public internal(set) var thermalThrottleWindowNS: UInt64 = 0
  /// Passes run, threads periodic balancing moved, and frequency passes.
  public internal(set) var passes: UInt64 = 0
  public internal(set) var balanceMoves: UInt64 = 0
  public internal(set) var frequencyPasses: UInt64 = 0

  @_semantics("tarwin.context.any")
  static var never: UInt64 { .max }

  @_semantics("tarwin.context.any")
  init(id: UInt32, firstCPU: Int, now: UInt64) {
    self.id = id
    self.firstCPU = firstCPU
    lastPassAt = now
  }
}

/// One processor as the scheduler is told of it at boot.
public struct KernelSchedulerCPU: Equatable, Sendable {
  /// The frequency domain the processor belongs to.
  public let cluster: UInt32
  /// The instruction-set features it has, as placement compares them.
  public let features: UInt64
  /// Its capacity and energy cost from the firmware model (section 12.6).
  public let capacity: UInt32
  public let energy: UInt32
  public let efficiency: Bool
  /// Its physical core, normalized at the platform boundary to the compact
  /// identifiers `0..<c`, and whether its processor model leaks between the
  /// hardware threads of one core (section 25.8). Single-threaded machines
  /// may leave both at their defaults.
  public let core: UInt32
  public let vulnerableToSiblingLeak: Bool
  /// The exact energy-evaluation class assigned after comparing normalized
  /// performance-state table content. CPUs may share a nonzero class only
  /// when their evaluation inputs are equivalent. Zero is the unrefined
  /// class of a composition with no energy evaluation.
  public let energyPlacementClass: UInt16

  @_semantics("tarwin.context.any")
  public init(
    cluster: UInt32, features: UInt64, capacity: UInt32, energy: UInt32, efficiency: Bool,
    core: UInt32 = 0, vulnerableToSiblingLeak: Bool = false, energyPlacementClass: UInt16 = 0
  ) {
    self.cluster = cluster
    self.features = features
    self.capacity = capacity
    self.energy = energy
    self.efficiency = efficiency
    self.core = core
    self.vulnerableToSiblingLeak = vulnerableToSiblingLeak
    self.energyPlacementClass = energyPlacementClass
  }
}

/// What one processor keeps for itself. Only that processor writes it, with
/// interrupts masked; `onProcessor` is also read by the others under the
/// scheduler lock.
public struct KernelSchedulerProcessor {
  /// The thread whose stack the processor is on; zero is its idle context.
  public internal(set) var onProcessor: UInt64 = 0
  /// The processor's cluster, as an index of the scheduler's clusters, and
  /// the next processor of that cluster or -1. Written at composition.
  var cluster: Int = 0
  var nextInCluster: Int = -1
  /// The earliest wake evidence idle prediction may use; nil when neither a
  /// concrete deadline nor uncertain evidence constrains the idle state.
  public internal(set) var programmedDeadline: UInt64?
  /// Waits for an interrupt, and those the governor gave an idle state.
  public internal(set) var idleWaits: UInt64 = 0
  public internal(set) var governedIdleWaits: UInt64 = 0
  public internal(set) var timerInterrupts: UInt64 = 0
  public internal(set) var rescheduleInterrupts: UInt64 = 0
  /// Threads this processor pulled when it became idle.
  public internal(set) var pulls: UInt64 = 0
  /// The platform's independent thermal evidence, written under the
  /// scheduler lock by the processor publishing that evidence. The scheduler
  /// combines it with positive frequency-enforcement evidence before
  /// publishing the placement environment's headroom bit.
  var platformThermalHeadroom = true
  /// Section 12.9: the window in which this processor cannot be preempted.
  /// The processor is inside the body of a direct operation, and it holds
  /// the scheduler lock for an operation that may be asked for again inside
  /// itself (`KernelScheduler.held`).
  var inDirect = false
  var holdsLock = false
  var budget = PreemptionBudgetMonitor()
  var disabledSince: UInt64 = 0
  /// The longest such window under the scheduler lock, in nanoseconds, how
  /// many there were and how many were over the bound.
  public internal(set) var longestDisabled: UInt64 = 0
  public internal(set) var disabledWindows: UInt64 = 0
  public internal(set) var disabledWindowsOverBudget: UInt64 = 0

  @_semantics("tarwin.context.any")
  init() {}
}

/// Counts of the whole composition, written under the scheduler lock.
public struct KernelSchedulerCounters {
  /// Reschedule interrupts sent.
  public internal(set) var reschedulesSent: UInt64 = 0
  /// Moves refused because the thread's registers were still on a processor.
  public internal(set) var liveFrameRefusals: UInt64 = 0
  /// Longest stretch, in counter ticks, from the start of interrupt thread
  /// work to the switch it ends in.
  public internal(set) var longestThreadWorkTicks: UInt64 = 0

  @_semantics("tarwin.context.any")
  init() {}
}

/// Why a thread that gave its processor away in a direct operation runs
/// again.
public enum KernelDirectEnd: UInt8, Equatable, Sendable {
  /// It never left, or the scheduler runs it again: it was switched to, or
  /// took its scheduling context back.
  case resumed
  /// Its wait was ended because the operation's deadline passed.
  case deadline
  /// Its wait was ended because the thread is being stopped.
  case cancelled
}

/// How a sleep to a deadline ended.
public enum KernelSleepEnd: Equatable, Sendable {
  /// The deadline had passed, or passed while the thread slept.
  case deadline
  /// Another thread woke this one first.
  case woken
  /// The timer queue is full: the thread did not sleep.
  case refused
}
