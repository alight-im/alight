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
/// zero `remainingTimers` together are the exact evidence that the
/// processor holds nothing of the scheduler's any more and may be powered
/// down. Anything else is the hotplug path's evidence for leaving it
/// powered and retrying when the named state ends.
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

/// The exact gate at which a returning processor's ordered hotplug
/// restoration stopped. `.processorOnline` means placement was already open,
/// so the operation had no proof that it was restoring the offline transition
/// whose comparator and center generation were withdrawn; the registration was
/// not touched. `.deepRegistrationUnavailable` means placement was still
/// closed but the platform could not establish a positive replacement
/// scheduler identity, so placement remains closed. Only `.restored` carries
/// the replacement binding whose publication preceded reopening.
public enum KernelSchedulerOfflineRestoration: Equatable, Sendable {
  case invalidCPU
  case processorOnline
  case deepRegistrationUnavailable
  case restored(KernelSchedulerDeepDeadlineBinding)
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
  /// counts are zero or name the state it waits for. Each call continues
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

    let outcome = unsafe coordinator.pointee.evacuateOfflineCPU(
      cpu, now: monotonic(), environments: environmentBuffer, ledger: &ledger.pointee,
      threads: storage,
      placement: { thread, _ in Platform.placement(of: thread) },
      energyEvaluation: { cpu, demand in wakeEnergyEvaluation(cpu: cpu, demandPpb: demand) },
      migrateMachineFrame: { thread, from, to in frameMayMove(thread, from, to) },
      didMigrate: { thread, _, to in
        setResident(thread, to)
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
      // Under the scheduler lock a successful preflight makes the export
      // and the import exact; `exported` is the record just peeked. Both
      // ends must first prove that the queues being changed are the exact
      // owners their deadline-center registrations name: migration is queue
      // mutation on both processors, never merely memory movement.
      let destinationAccepts = unsafe timers(resident).pointee.canAcceptMigration(
        pending, from: timers(cpu).pointee)
      let acceptable = sleepTimerQueueMutationOwned(on: cpu)
        && sleepTimerQueueMutationOwned(on: resident)
        && destinationAccepts
      guard acceptable,
        let exported = unsafe timers(cpu).pointee.takeEarliestForMigration(),
        exported == pending
      else {
        if result.firstTimerFailure == 0 { result.firstTimerFailure = pending.cookie }
        break
      }
      let key = unsafe timers(resident).pointee.armMigrated(
        exported, from: timers(cpu).pointee)
      guard let key else {
        if result.firstTimerFailure == 0 { result.firstTimerFailure = pending.cookie }
        break
      }
      unsafe record.pointee.sleepTimer = key
      unsafe record.pointee.sleepCPU = resident
      result.migratedTimers += 1
      timerBudget -= 1
      notify(resident, from: here)
    }
    // The queue already accounts its occupied slots exactly; counting them
    // by audit would make a bounded pass cost every timer left behind.
    result.remainingTimers = unsafe timers(cpu).pointee.count

    settle(here)
    leave(mask)
    return result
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

  /// Restore one processor's scheduler registration as it returns from the
  /// offline transition. Registration is serialized with scheduler-source
  /// publication by the same lock; the platform discards comparator belief
  /// hardware may have lost while powered down. Placement remains closed here:
  /// the hotplug path reopens it only after this positive identity exists, and
  /// the returning processor's first settle publishes whatever wake it owns.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func restoreOfflineDeepDeadline(
    _ cpu: Int
  ) -> KernelSchedulerDeepDeadlineBinding? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let mask = enter()
    let binding = Platform.restoreDeepTimerScheduler(on: cpu)
    leave(mask)
    return binding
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
    guard let binding = Platform.restoreDeepTimerScheduler(on: cpu) else {
      leave(mask)
      return .deepRegistrationUnavailable
    }
    unsafe environments[cpu] = SchedulerCPUEnvironment(
      online: true, thermalHeadroom: old.thermalHeadroom,
      runningSiblingJob: old.runningSiblingJob)
    unsafe coordinator.pointee.setOnline(cpu: cpu, true)
    leave(mask)
    return .restored(binding)
  }
}
