import TarwinSched
import TarwinTimeDeep

// Evacuation of a processor taken out of placement, as a kernel runs it
// (Tarwin.md sections 12.6 and 12.8). The hotplug path first takes the
// processor offline, so no wake lands behind the threads leaving it, then
// evacuates: every resident thread the run queue can capture moves to the
// CPU section 12.6 chooses among the survivors with its exact state, and
// every sleep timer armed on the processor follows its thread with its
// exact deadline, window and wake mark (TS-175: ownership transfer, never
// cancel-and-rearm). What cannot move — the thread the processor is still
// running, a thread inside a synchronous-IPC donation, a timer whose owner
// stayed — is exact evidence in the report, and the processor must not be
// powered down while any of it remains.
//
// For every `unsafe` in this file: the storage is what `compose` laid out
// for `cpuCount` processors; a processor index comes from the platform, a
// run queue or a thread's record and is below `cpuCount`; a thread's record
// is the one the platform keeps in the thread, in place while the run
// queues hold the thread, and it is read and written under the scheduler
// lock, which the caller holds for the whole operation.

/// What one `evacuateOffline` operation did. Zero `remainingThreads` and
/// zero `remainingTimers` after a complete resident scan are the exact
/// evidence that the processor holds nothing of the scheduler's any more and
/// may be powered down. An incomplete scan is not withdrawal evidence even
/// when the migration it performed happened to empty both queues; one later
/// bounded pass supplies the clean empty scan. Anything else is the hotplug
/// path's evidence for leaving the processor powered and retrying when the
/// named state ends.
public struct KernelSchedulerEvacuation: Equatable, Sendable {
  public var migratedThreads = 0
  public var remainingThreads = 0
  public var migratedTimers = 0
  public var remainingTimers = 0
  public var scanIncomplete = false
  /// Thread identity of the first resident that did not move; zero when
  /// every scanned resident moved.
  public var firstFailureThread: UInt64 = 0
  public var firstFailure: SchedulerEvacuationFailure?
  /// Cookie of the first sleep timer that could not follow its thread;
  /// zero when every timer of the processor moved or none was armed.
  public var firstTimerFailure: UInt64 = 0

  public init() {}
}

/// The serialized withdrawal evidence of one evacuated processor's scheduler
/// deadline registration. Which case applies is decided by the CPU executing
/// the hotplug operation: only the lane owner may write its architectural
/// comparator, while a foreign CPU receives exact owner-kick evidence.
public enum KernelSchedulerDeepDeadlineWithdrawal {
  case owner(DeepTimerReplanResult<Bool>)
  case remote(DeepTimerRemoteResult<Bool>)

  /// Whether the center registration was removed. False preserves every lane
  /// publication because the evacuation evidence or positive scheduler
  /// identity did not permit withdrawal.
  public var mutation: Bool {
    switch self {
    case .owner(let result): return result.mutation
    case .remote(let result): return result.mutation
    }
  }
}

/// What a hotplug controller may do after one bounded evacuation pass.
/// `.scanRequired` means the rotating resident scan has not yet examined the
/// whole queue, so another immediate pass can reach migratable residents the
/// narrow scan window hid. `.timerDrainRequired` means every resident has had
/// its scan chance, the timer queue still holds entries, and the last pass
/// proved drain progress; another immediate pass can continue that exact
/// ownership transfer. The two waiting outcomes mean the scan is complete
/// and immediate repetition cannot change the named evidence: resident state
/// (a running, donating or otherwise uncapturable thread) or timer state
/// (a full destination, absent owner evidence or another pre-mutation
/// refusal) must end first. `.complete` is the only power-down evidence.
public enum KernelSchedulerEvacuationContinuation: Equatable, Sendable {
  case complete
  case scanRequired
  case timerDrainRequired
  case waitForResidentState
  case waitForTimerState
}

/// The exact continuation of one evacuation pass. Completion is deliberately
/// the same evidence shape center withdrawal already requires: zero remaining
/// threads and timers after a complete scan. Empty counters beside an
/// incomplete-scan mark are not enough, because the scan shape is the
/// contract hotplug evidence carries even when the final migration happened
/// to empty the queue; one further bounded pass over the now-empty queue
/// supplies that exact clean scan. Otherwise an incomplete scan always
/// requires another pass: the residents it did not name may be migratable,
/// and the rotating cursor reaches them without making the interrupt-masked
/// window wider. Once the scan is complete, a timer drain that moved an
/// entry may still usefully continue immediately, including behind a
/// resident that cannot move, because timers whose owners did move are
/// independent exact ownership transfers. When no timer moved,
/// unmigrated residents are the first stable evidence for the controller to
/// wait on; with no resident left, timer migration is the only state left to
/// wait for.
@_semantics("tarwin.context.any")
public func kernelSchedulerEvacuationContinuation(
  after pass: KernelSchedulerEvacuation
) -> KernelSchedulerEvacuationContinuation {
  if pass.remainingThreads == 0, pass.remainingTimers == 0 {
    return pass.scanIncomplete ? .scanRequired : .complete
  }
  if pass.scanIncomplete { return .scanRequired }
  if pass.remainingTimers != 0, pass.migratedTimers != 0 { return .timerDrainRequired }
  if pass.remainingThreads != 0 { return .waitForResidentState }
  if pass.remainingTimers != 0 { return .waitForTimerState }
  return .complete
}

/// Accumulated evidence of one hotplug evacuation drive. The per-pass
/// `remaining` and `scanIncomplete` fields are deliberately the latest pass's
/// state, not totals: they are the queue's present proof, while migration
/// totals are cumulative. The first failure fields remain the first state
/// that refused movement during the drive, even when a later external change
/// lets that resident or timer move; they are diagnostic history, never the
/// empty-processor predicate.
public struct KernelSchedulerEvacuationProgress: Equatable, Sendable {
  /// The one processor whose hotplug evacuation this evidence describes.
  /// Refusing to fold another processor's passes into the drive keeps the
  /// remainder and migration history exact instead of merely numerically
  /// plausible.
  public let cpu: Int
  public private(set) var evacuation = KernelSchedulerEvacuation()
  /// Number of bounded passes absorbed into `evacuation`.
  public private(set) var passes = 0
  /// What the controller may do after the latest pass. Before the first pass
  /// this is `.scanRequired` because no resident window has been examined.
  public private(set) var continuation: KernelSchedulerEvacuationContinuation = .scanRequired

  @_semantics("tarwin.context.any")
  public init(cpu: Int) {
    self.cpu = cpu
    // Before the first pass there is no scan evidence at all. Marking the
    // initial report incomplete keeps an untouched drive from masquerading
    // as exact empty-processor evidence; `absorbPass` replaces this with the
    // first real pass's scan shape.
    evacuation.scanIncomplete = true
  }

  /// Whether the latest evidence proves the processor empty. This is the
  /// same center-withdrawal predicate as one pass, applied to the completed
  /// drive's latest queue state.
  @_semantics("tarwin.context.any")
  public var processorEmpty: Bool {
    kernelSchedulerEvacuationEmptiedProcessor(evacuation)
  }

  /// Fold one bounded pass into the drive and answer its exact continuation.
  /// The pass must have been produced for `cpu`; the type cannot re-prove
  /// that caller contract because one pass report does not carry processor
  /// identity. Migration counts accumulate; remainder and scan shape are
  /// replaced by the latest pass because every migrated object is gone from
  /// the source queue and the rotating scan's newer window is the accurate
  /// one.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func absorbPass(
    _ pass: KernelSchedulerEvacuation
  ) -> KernelSchedulerEvacuationContinuation {
    passes += 1
    evacuation.migratedThreads += pass.migratedThreads
    evacuation.migratedTimers += pass.migratedTimers
    evacuation.remainingThreads = pass.remainingThreads
    evacuation.remainingTimers = pass.remainingTimers
    evacuation.scanIncomplete = pass.scanIncomplete
    if evacuation.firstFailure == nil, pass.firstFailure != nil {
      evacuation.firstFailureThread = pass.firstFailureThread
      evacuation.firstFailure = pass.firstFailure
    }
    if evacuation.firstTimerFailure == 0 { evacuation.firstTimerFailure = pass.firstTimerFailure }
    continuation = kernelSchedulerEvacuationContinuation(after: pass)
    return continuation
  }
}

/// The exact gate at which a returning processor's ordered hotplug
/// restoration stopped. `.processorOnline` means placement was already open,
/// so the operation had no proof that it was restoring the offline transition
/// whose comparator and center generation were withdrawn; the registration was
/// not touched. `.deepRegistrationUnavailable` means placement was still
/// closed but the platform could not establish a positive replacement
/// scheduler identity pair, so placement remains closed. Only `.restored` carries
/// the replacement execution and sleep-queue bindings whose publication preceded
/// reopening.
public enum KernelSchedulerOfflineRestoration: Equatable, Sendable {
  case invalidCPU
  case processorOnline
  case deepRegistrationUnavailable
  case restored(KernelSchedulerDeepDeadlineSources)
}

extension KernelScheduler {
  /// Move migratable threads and sleep timers off a processor being taken
  /// offline, one bounded pass at a time. Placement is closed first, so no
  /// wake lands behind the leaving threads; then at most `storage.count`
  /// residents migrate, each to the CPU section 12.6 chooses among the
  /// survivors with its exact state, and at most as many of the processor's
  /// armed sleep timers follow their threads with their exact deadline,
  /// window and wake mark. The pass is bounded so that the interrupt-masked
  /// window stays inside section 12.9's discipline on a populated
  /// processor: the hotplug path calls again until the report's remaining
  /// counts are zero after a complete scan or name the state it waits for.
  /// `kernelSchedulerEvacuationContinuation` is the exact interpretation of
  /// that scan, migration and remainder evidence. Each call continues
  /// exactly where the last one stopped: migrated threads and timers are
  /// gone from the processor's queues, and the resident scan rotates past
  /// the window it copied so an unmigratable resident at the front of narrow
  /// storage cannot hide migratable residents behind it forever.
  ///
  /// `storage` is the caller's pinned scan memory: its width is the pass
  /// budget. The scan reads at most `storage.count` resident slots of the
  /// one queue and each migration costs what a wake migration costs, however
  /// large the machine is. The thread the processor is running cannot
  /// migrate while it runs: the hotplug path evacuates after that thread
  /// has switched away for the last time, or accepts it in the report as
  /// the evidence that the processor is not yet empty. Nil only when `cpu`
  /// is not a processor of the machine.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public func evacuateOffline(
    _ cpu: Int, threads storage: UnsafeMutableBufferPointer<UInt64>
  ) -> KernelSchedulerEvacuation? {
    guard cpu >= 0, cpu < cpuCount, storage.count > 0 else { return nil }
    let mask = enter()
    let here = Platform.currentCPU()
    var result = KernelSchedulerEvacuation()

    // Close placement first, so no wake lands behind the leaving threads.
    if unsafe environments[cpu].online {
      let old = unsafe environments[cpu]
      unsafe environments[cpu] = SchedulerCPUEnvironment(
        online: false, thermalHeadroom: old.thermalHeadroom,
        runningSiblingJob: old.runningSiblingJob)
      unsafe coordinator.pointee.setOnline(cpu: cpu, false)
    }

    let migrationNow = monotonic()
    let outcome = unsafe coordinator.pointee.evacuateOfflineCPU(
      cpu, now: migrationNow, environments: environmentBuffer, ledger: &ledger.pointee,
      threads: storage,
      placement: { thread, _ in Platform.placement(of: thread) },
      energyEvaluation: { cpu, demand in wakeEnergyEvaluation(cpu: cpu, demandPpb: demand) },
      migrateMachineFrame: { thread, from, to in frameMayMove(thread, from, to) },
      didMigrate: { thread, source, to in
        setResident(thread, to)
        noteMigrationFrequencyEvidence(from: source, to: to, now: migrationNow, from: here)
        notify(to, from: here)
      })
    if case .report(let report) = outcome {
      result.migratedThreads = report.migrated
      result.remainingThreads = report.remaining
      result.scanIncomplete = report.scanIncomplete
      if let failure = report.firstFailure {
        result.firstFailureThread = report.firstFailureThread
        result.firstFailure = failure
      }
    }

    // The sleep timers armed on this processor follow their threads. The
    // queue holds nothing else: kernel timer objects are the platform's
    // own lanes. Earliest-first draining is exact ownership transfer; a
    // timer whose thread is still resident here cannot follow it, and is
    // the evidence that ends the drain.
    var timerBudget = storage.count
    while timerBudget > 0, let pending = unsafe timers(cpu).pointee.peekEarliestForMigration() {
      let thread = pending.cookie
      guard let record = unsafe Platform.record(of: thread),
        unsafe record.pointee.sleepTimer == pending.key
      else {
        result.firstTimerFailure = pending.cookie
        break
      }
      let resident = unsafe record.pointee.resident
      guard resident >= 0, resident < cpuCount, resident != cpu else {
        if result.firstTimerFailure == 0 { result.firstTimerFailure = pending.cookie }
        break
      }
      // Under the scheduler lock the migration adapter's successful
      // preflight makes the export and the import exact. Deep compositions
      // use the typed system-clock plan: both queue construction identities
      // must equal their live projection registration tokens before the
      // destructive export, both exact queue projections are republished,
      // and the executing lane owner's comparator is repaired before the
      // operation returns its owner-kick evidence. Direct compositions
      // perform the same queue transfer with construction-identity
      // validation and no center state. Migration is queue mutation on both
      // processors, never merely memory movement.
      let sourceKey = DeepTimerKey(domain: .monotonic, timer: pending.key)
      var migrationEntry = DeepTimerMigrationEntry(
        domain: .monotonic, cookie: pending.cookie,
        source: sourceKey, destination: sourceKey)
      let migration = unsafe withUnsafeMutablePointer(to: &migrationEntry) { entryPointer in
        let output = UnsafeMutableBufferPointer(start: entryPointer, count: 1)
        return Platform.migrateSleepTimerQueueBatch(
          from: cpu, to: resident,
          sourceQueue: &timers(cpu).pointee,
          destinationQueue: &timers(resident).pointee,
          clock: clocks.pointee, counter: Platform.counterTicks(),
          output: output)
      }
      // Batch refusal after movement is evidence about a later timer in
      // the bounded transfer, not corruption of the exact timer already
      // moved. The output entry is authoritative for the moved timer.
      guard migration.batch.moved == 1,
        migrationEntry.cookie == pending.cookie,
        migrationEntry.source.timer == pending.key
      else {
        if result.firstTimerFailure == 0 { result.firstTimerFailure = pending.cookie }
        break
      }
      let key = migrationEntry.destination.timer
      unsafe record.pointee.sleepTimer = key
      unsafe record.pointee.sleepCPU = resident
      result.migratedTimers += 1
      timerBudget -= 1
      // A deep migration carries exact owner-kick evidence: a later existing
      // compare is deliberately quiet because it already wakes the owner too
      // early rather than too late. Direct compositions have no center state
      // from which to compute that evidence, so they keep the unconditional
      // scheduler interrupt that makes the destination settle its comparator.
      if migration.destinationNeed?.requiresKick ?? true {
        notify(resident, from: here)
      }
    }
    // The queue already accounts its occupied slots exactly; counting them
    // by audit would make a bounded pass cost every timer left behind.
    result.remainingTimers = unsafe timers(cpu).pointee.count

    settle(here)
    leave(mask)
    return result
  }

  /// Drive evacuation through at most `maximumPasses` of the bounded passes
  /// above, stopping as soon as the exact continuation says an immediate pass
  /// cannot make further progress. Each pass still owns only its own narrow
  /// scan window and timer budget; the driver releases the scheduler lock
  /// between passes, so this convenience never widens one interrupt-masked
  /// evacuation window into an unbounded hotplug critical section. The total
  /// number of passes is the caller's explicit composition bound. It must be
  /// chosen from the hotplug latency budget and the scan storage width, not
  /// from a hoped-for population size.
  ///
  /// The drive continues immediately only while evidence says progress is
  /// still available: a rotating scan must finish naming the residents, or a
  /// timer drain that moved an entry may continue even while an uncapturable
  /// resident remains. Once no timer ownership transfer is immediately
  /// productive, a complete scan that leaves a running, donating or
  /// uncapturable resident stops as `.waitForResidentState`; with residents
  /// empty, a timer pre-mutation refusal with no drain progress stops as
  /// `.waitForTimerState`. Hotplug must wait for that external state instead
  /// of spinning inside the scheduler. A
  /// returned `.scanRequired` or `.timerDrainRequired` after `maximumPasses`
  /// means the caller's pass budget ran out before stable evidence; resume
  /// the same progress value so migration totals and first-refusal history
  /// remain the evidence of this one processor's hotplug drive while the
  /// queue's rotating cursor supplies the scan continuity. False means the
  /// CPU, scan storage, pass bound or progress identity is invalid.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func evacuateOfflineBounded(
    _ cpu: Int, threads storage: UnsafeMutableBufferPointer<UInt64>, maximumPasses: Int,
    into progress: inout KernelSchedulerEvacuationProgress
  ) -> Bool {
    guard cpu >= 0, cpu < cpuCount, maximumPasses > 0, storage.count > 0,
      progress.cpu == cpu
    else { return false }
    var passesThisCall = 0
    while passesThisCall < maximumPasses {
      guard let pass = unsafe evacuateOffline(cpu, threads: storage) else { return false }
      passesThisCall += 1
      switch progress.absorbPass(pass) {
      case .scanRequired, .timerDrainRequired:
        continue
      case .complete, .waitForResidentState, .waitForTimerState:
        return true
      }
    }
    return true
  }

  /// Start a hotplug evacuation drive for `cpu` and run it under the bounded
  /// continuation rule above. Use the `into` form when an earlier invocation
  /// exhausted its pass budget or when hotplug waited for resident or timer
  /// state: the cumulative evidence must remain tied to the same processor
  /// rather than being restarted as though nothing had migrated. Nil means
  /// the CPU, scan storage or pass bound is invalid.
  @_semantics("tarwin.context.any")
  public func evacuateOfflineBounded(
    _ cpu: Int, threads storage: UnsafeMutableBufferPointer<UInt64>, maximumPasses: Int
  ) -> KernelSchedulerEvacuationProgress? {
    var progress = KernelSchedulerEvacuationProgress(cpu: cpu)
    guard unsafe evacuateOfflineBounded(
      cpu, threads: storage, maximumPasses: maximumPasses, into: &progress)
    else { return nil }
    return progress
  }

  /// Withdraw an evacuated processor's scheduler deadline-center registration
  /// under the same scheduler lock that serializes every scheduler-source
  /// publication. This ordering is the scheduler-source race-freedom proof of
  /// hotplug: a settle cannot publish through the old key after removal, and
  /// withdrawal cannot sample center evidence from a different scheduler-source
  /// mutation. The platform hook remains responsible for the lane-wide
  /// serialization that excludes concurrently in-flight foreign subsystem
  /// publications.
  ///
  /// The owner form is selected only when the operation executes on the
  /// outgoing CPU; otherwise the platform cannot write that CPU's
  /// architectural comparator and the remote result carries the exact kick
  /// evidence. Before using the remote form, hotplug must already have run
  /// the outgoing processor's owner-local quiescence (ordinarily through the
  /// machine's remote-call mechanism) and obtained positive evidence that its
  /// comparator is disarmed. The center withdrawal below cannot retract a
  /// compare interrupt that is still armed or pending on the owner. Nil means
  /// the CPU is absent or the platform has no valid scheduler registration to
  /// act on.
  @_semantics("tarwin.context.any")
  public func withdrawEvacuatedOfflineDeepDeadline(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation
  ) -> KernelSchedulerDeepDeadlineWithdrawal? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let mask = enter()
    let here = Platform.currentCPU()
    let withdrawal: KernelSchedulerDeepDeadlineWithdrawal?
    if here == cpu {
      withdrawal = Platform.withdrawEvacuatedDeepTimerSchedulerOnOwner(
        cpu, evacuation: evacuation, clock: unsafe clocks.pointee).map { .owner($0) }
    } else {
      withdrawal = Platform.withdrawEvacuatedDeepTimerSchedulerFromRemote(
        cpu, evacuation: evacuation, clock: unsafe clocks.pointee,
        counter: Platform.counterTicks()).map { .remote($0) }
    }
    leave(mask)
    return withdrawal
  }

  /// Restore one processor's scheduler registration pair as it returns from
  /// the offline transition. Registration is serialized with scheduler-source
  /// publication by the same lock; the platform discards comparator belief
  /// hardware may have lost while powered down. Placement remains closed here:
  /// the hotplug path reopens it only after both positive identities exist,
  /// and the returning processor's first settle publishes whatever wake it owns.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func restoreOfflineDeepDeadline(
    _ cpu: Int
  ) -> KernelSchedulerDeepDeadlineSources? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let mask = enter()
    let sources = Platform.restoreDeepTimerScheduler(on: cpu)
    leave(mask)
    return sources
  }

  /// Restore one offlined processor's scheduler registration and reopen it to
  /// placement in the same scheduler serialization. This is the ordered return
  /// half of CPU hotplug: the replacement center generation must exist before
  /// any wake may name the processor, because that first wake's publication
  /// needs positive scheduler identity in the lane whose comparator belief was
  /// discarded across power loss. Performing the two mutations under this one
  /// lock leaves no window in which placement is open behind a withdrawn or
  /// not-yet-restored registration.
  ///
  /// The closed placement bit is required hotplug evidence, not an incidental
  /// precondition. If it is already open the operation refuses as
  /// `.processorOnline` rather than replacing a live registration or hiding a
  /// caller that missed the offline transition. If the platform cannot form a
  /// positive replacement identity, placement remains closed and the machine
  /// must keep the processor out of service. A successful result is therefore
  /// exact evidence of both halves in order: deep registration first, open
  /// placement second.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func restoreOfflineDeepDeadlineAndPlacement(
    _ cpu: Int
  ) -> KernelSchedulerOfflineRestoration {
    guard cpu >= 0, cpu < cpuCount else { return .invalidCPU }
    let mask = enter()
    let old = unsafe environments[cpu]
    guard !old.online else {
      leave(mask)
      return .processorOnline
    }
    guard let sources = Platform.restoreDeepTimerScheduler(on: cpu) else {
      leave(mask)
      return .deepRegistrationUnavailable
    }
    unsafe environments[cpu] = SchedulerCPUEnvironment(
      online: true, thermalHeadroom: old.thermalHeadroom,
      runningSiblingJob: old.runningSiblingJob)
    unsafe coordinator.pointee.setOnline(cpu: cpu, true)
    leave(mask)
    return .restored(sources)
  }
}
