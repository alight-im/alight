import TarwinSched

// Work-interval scheduling (Tarwin.md section 12.4), as a kernel runs it.
// The WorkInterval object owner serializes the interval with the scheduler
// lock. Its `intervalChanged` hook is `applyWorkIntervalBoostsLocked`, and
// its `memberLeft` hook is `clearWorkIntervalBoostLocked`; neither switches
// a thread because the object may still be borrowed where the hook runs. A
// scheduler-lock wrapper settles the caller's processor after the object
// operation, before it releases the lock.
//
// For every `unsafe` in this file: the storage is what `compose` laid out
// for `cpuCount` processors; a processor index comes from the platform, a
// run queue or a thread's record and is below `cpuCount`; a thread's record
// is the one the platform keeps in the thread, in place while the run
// queues hold the thread, and it is read under the scheduler lock, which
// the caller holds for every `Locked` operation.
@safe
struct KernelSchedulerWorkIntervalResidency<Platform: KernelSchedulerPlatform>:
  SchedulerWorkIntervalResidency
{
  let cpuCount: Int

  // Invariant: the platform record is the one the owner keeps for the thread;
  // it is read under the scheduler lock, as WorkIntervals.swift's header
  // states for the operations using this projection.
  @_semantics("tarwin.context.any")
  func residentCPU(of thread: UInt64) -> Int? {
    guard let record = unsafe Platform.record(of: thread) else { return nil }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount else { return nil }
    return resident
  }
}

extension KernelScheduler {
  /// Raise or clear every member's independent work-interval boost from the
  /// interval's current estimate and deadline. Members are validated before
  /// the first run queue changes; an unknown thread or one no longer resident
  /// makes the whole application fail rather than leaving a partial boost.
  /// Every processor holding a member is told to select again. The same
  /// membership pass marks the frequency input changed: the interval's
  /// estimate, deadline, activity and membership are frequency evidence even
  /// when every member is queued or sleeping, and the object owner has already
  /// serialized exactly that change before invoking this hook. Frequency
  /// evidence is therefore marked even when boost validation fails for one
  /// member; the valid members' clusters still owe the observation.
  /// The caller holds the scheduler lock and settles its own processor after
  /// the object operation that made this change.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func applyWorkIntervalBoostsLocked(
    _ interval: borrowing WorkInterval, now: UInt64
  ) -> Bool {
    let here = Platform.currentCPU()
    let applied = unsafe coordinator.pointee.applyWorkIntervalBoosts(
      interval, now: now,
      resident: { thread in
        guard let record = unsafe Platform.record(of: thread) else { return nil }
        let resident = unsafe record.pointee.resident
        guard resident >= 0, resident < cpuCount else { return nil }
        return resident
      })
    if applied {
      interval.forEachMember { thread in
        guard let record = unsafe Platform.record(of: thread) else { return }
        let resident = unsafe record.pointee.resident
        guard resident >= 0, resident < cpuCount else { return }
        noteFrequencyEvidence(on: resident, now: now, from: here)
        notify(resident, from: here)
      }
      return true
    }
    // Boost validation failed before any queue mutation. The interval object
    // still changed, so valid members' clusters still owe the frequency
    // observation even though no processor is told to select again.
    interval.forEachMember { thread in
      guard let record = unsafe Platform.record(of: thread) else { return }
      let resident = unsafe record.pointee.resident
      guard resident >= 0, resident < cpuCount else { return }
      noteFrequencyEvidence(on: resident, now: now, from: here)
    }
    return false
  }

  /// Clear the boost an interval raised for a thread that left it. Leaving
  /// also removes the thread's residency from the interval's frequency input;
  /// that evidence is marked before the boost queue mutation is examined so
  /// teardown ordering cannot keep the old cluster's demand invisible. The
  /// caller holds the scheduler lock and settles its own processor after the
  /// object operation that made this change.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func clearWorkIntervalBoostLocked(_ thread: UInt64, now: UInt64) -> Bool {
    guard let record = unsafe Platform.record(of: thread) else { return false }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount else { return false }
    let here = Platform.currentCPU()
    noteFrequencyEvidence(on: resident, now: now, from: here)
    guard unsafe heart(resident).pointee.stateWorkIntervalBoost(thread, enabled: false, now: now)
    else { return false }
    notify(resident, from: here)
    return true
  }

  /// Normalized frequency demand one active interval places on `cluster`,
  /// using the embedded owner record's exact resident CPU. This locked form
  /// is what the scheduler's frequency pass and the platform's
  /// `workIntervalDemandPpb` hook must use: residency is already maintained
  /// at every admission and migration, so rediscovering it by multiplying
  /// interval membership by the frequency domain's width would make the hot
  /// frequency pass scale with the wrong machine dimension. Unknown or
  /// nonresident members contribute zero, exactly as the coordinator's
  /// primitive defines.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  public func workIntervalFrequencyDemandLocked(
    cluster: UInt32, interval: borrowing WorkInterval, now: UInt64
  ) -> UInt32? {
    unsafe coordinator.pointee.workIntervalFrequencyDemand(
      cluster: cluster, interval: interval, now: now,
      resident: { thread in
        guard let record = unsafe Platform.record(of: thread) else { return nil }
        let resident = unsafe record.pointee.resident
        guard resident >= 0, resident < cpuCount else { return nil }
        return resident
      })
  }

  /// Maximum normalized frequency demand across the interval owner's active
  /// intervals, using exact owner residency rather than per-CPU rediscovery.
  /// The active-list visit remains the object owner's serialized evidence:
  /// the scheduler never scans inactive interval objects, while each active
  /// interval costs its membership rather than membership times cluster
  /// width.
  // Invariant: as this file's header states; the scheduler lock is held and
  // `forEachActive` is the object owner's serialized non-escaping visit.
  @_semantics("tarwin.context.any")
  public func maximumWorkIntervalFrequencyDemandLocked(
    cluster: UInt32, at now: UInt64,
    forEachActive: (_ body: (borrowing WorkInterval) -> Void) -> Void
  ) -> UInt32? {
    unsafe coordinator.pointee.maximumWorkIntervalFrequencyDemand(
      cluster: cluster, at: now,
      resident: KernelSchedulerWorkIntervalResidency<Platform>(cpuCount: cpuCount),
      forEachActive: forEachActive)
  }

  /// Wake a thread using its interval's completion-history demand as a floor
  /// over the thread's independent placement demand. This is the core-choice
  /// half of section 12.4: an active interval whose remaining work needs a
  /// faster core can move its member onto one, while the interval never
  /// overrides ISA, job, deadline, sibling-isolation or thermal admission.
  /// Membership is exact fail-closed evidence: asking this composition for a
  /// thread the interval does not contain wakes nothing rather than silently
  /// using an interval-unaware demand.
  ///
  /// The caller holds the scheduler lock and the interval object owner's
  /// serialization. When several intervals contain the thread, their owner
  /// must first fold the others into the platform's independent placement
  /// demand; this operation adds exactly the one interval passed here as a
  /// maximum, never a sum that would double-charge shared work.
  // Invariant: as this file's header states; the scheduler lock is held.
  // `interval` remains borrowed and immutable for the whole placement.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func wakeLocked(
    _ thread: UInt64, now: UInt64, owedAt: UInt64 = .max, from here: Int,
    workInterval interval: borrowing WorkInterval
  ) -> Bool {
    guard let record = unsafe Platform.record(of: thread) else { return false }
    let resident = unsafe record.pointee.resident
    let facts = Platform.placement(of: thread)
    let outcome = unsafe coordinator.pointee.wake(
      thread: thread, resident: resident, now: now, job: facts.job,
      requiredFeatures: facts.requiredFeatures, baseDemand: facts.demand,
      workInterval: interval,
      jobUsedPpb: facts.jobUsedPpb, jobLimitPpb: facts.jobLimitPpb,
      entitled: facts.entitled, environments: environmentBuffer,
      ledger: &ledger.pointee, owedAt: owedAt,
      energyEvaluation: { cpu, demand in wakeEnergyEvaluation(cpu: cpu, demandPpb: demand) },
      migrateMachineFrame: { thread, from, to in frameMayMove(thread, from, to) })
    return unsafe finishWakeLocked(outcome, now: now, record: record, from: here)
  }

  /// Wake a thread with one interval's placement demand and complete the
  /// scheduler operation on the caller's processor. The interval object
  /// owner uses this when a completion event wakes a member and it does not
  /// already hold the scheduler lock; the same fail-closed membership and
  /// admission rules as the locked form apply.
  // Invariant: as this file's header states; the interval remains serialized
  // by its object owner for the duration of the operation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func wake(_ thread: UInt64, workInterval interval: borrowing WorkInterval) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let woke = wakeLocked(
      thread, now: monotonic(), from: cpu, workInterval: interval)
    settle(cpu)
    leave(mask)
    return woke
  }

  /// Apply one interval's boost decision and complete the scheduler
  /// operation on the caller's processor. This is the unlocked form for an
  /// owner that does not already hold the scheduler lock; the object-call
  /// hooks use the locked form above.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func applyWorkIntervalBoosts(
    _ interval: borrowing WorkInterval, now: UInt64
  ) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let applied = applyWorkIntervalBoostsLocked(interval, now: now)
    settle(cpu)
    leave(mask)
    return applied
  }

  /// Clear one departing member's boost and complete the scheduler operation
  /// on the caller's processor.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func clearWorkIntervalBoost(_ thread: UInt64, now: UInt64) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let cleared = clearWorkIntervalBoostLocked(thread, now: now)
    settle(cpu)
    leave(mask)
    return cleared
  }
}
