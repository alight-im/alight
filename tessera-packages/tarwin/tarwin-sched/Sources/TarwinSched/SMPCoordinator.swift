/// Dynamic platform state for one logical CPU. The scheduler coordinator
/// combines this snapshot with the per-CPU heart's own idle and runnable-load
/// state; the caller produces both under the same scheduler composition lock.
public struct SchedulerCPUEnvironment: Equatable, Sendable {
  public let online: Bool
  public let thermalHeadroom: Bool
  public let runningSiblingJob: UInt64

  public init(online: Bool, thermalHeadroom: Bool, runningSiblingJob: UInt64) {
    self.online = online
    self.thermalHeadroom = thermalHeadroom
    self.runningSiblingJob = runningSiblingJob
  }
}

/// A stable reference to one per-CPU scheduler heart and its fixed hardware
/// placement properties. The referenced heart is per-CPU or otherwise pinned
/// memory whose lifetime covers the coordinator. Unchecked sendability is
/// that caller-owned-memory boundary; all mutation is serialized by the
/// caller's scheduler composition lock.
public struct SchedulerCPUReference<Machine: SchedulerMachine>: @unchecked Sendable {
  public let heart: UnsafeMutablePointer<SchedulerHeart<Machine>>
  public let cluster: UInt32
  public let features: UInt64
  public let capacity: UInt32
  public let energy: UInt32
  public let efficiency: Bool
  public let isolatedSiblings: Bool

  public init(
    heart: UnsafeMutablePointer<SchedulerHeart<Machine>>, cluster: UInt32,
    features: UInt64, capacity: UInt32, energy: UInt32, efficiency: Bool,
    isolatedSiblings: Bool
  ) {
    self.heart = heart
    self.cluster = cluster
    self.features = features
    self.capacity = capacity
    self.energy = energy
    self.efficiency = efficiency
    self.isolatedSiblings = isolatedSiblings
  }
}

/// Process placement and admission metadata for one periodic-balancing
/// candidate. The run queue deliberately does not duplicate job ownership or
/// image-feature state; the caller resolves both from the selected thread's
/// process under the same composition lock. `jobUsedPpb` excludes the
/// candidate's own reservation, matching run-queue migration preflight.
public struct SchedulerThreadPlacement: Equatable, Sendable {
  public let job: UInt64
  public let requiredFeatures: UInt64
  public let demand: UInt32
  public let jobUsedPpb: UInt64
  public let jobLimitPpb: UInt64
  public let entitled: Bool

  public init(
    job: UInt64, requiredFeatures: UInt64, demand: UInt32,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) {
    self.job = job
    self.requiredFeatures = requiredFeatures
    self.demand = demand
    self.jobUsedPpb = jobUsedPpb
    self.jobLimitPpb = jobLimitPpb
    self.entitled = entitled
  }
}

public enum SchedulerWakeRejection: Equatable, Sendable {
  case invalidRequest
  case invalidConfiguration
  case unknownThread
  case ambiguousThread
  case notRunnable(cpu: Int)
  case noEligibleCPU
  case snapshotFailed(cpu: Int)
  case machineFrameMigrationFailed(from: Int, to: Int)
  case queueMigrationFailed(from: Int, to: Int)
  case wakeRejected(cpu: Int)
}

public enum SchedulerBalanceRejection: Equatable, Sendable {
  case invalidConfiguration
  case invalidPlacement
  case noBalancingCandidate
  case noMigratableThread(cpu: Int)
  case snapshotFailed(cpu: Int)
  case noUsefulMigration
  case destinationNotIdle(cpu: Int)
  case destinationRejected(cpu: Int)
  case machineFrameMigrationFailed(from: Int, to: Int)
  case queueMigrationFailed(from: Int, to: Int)
}

public enum SchedulerBalanceOutcome: Equatable, Sendable {
  case migrated(thread: UInt64, from: Int, to: Int, transition: SchedulerSwitch)
  case rejected(SchedulerBalanceRejection)
}

public enum SchedulerWakeOutcome: Equatable, Sendable {
  case woke(cpu: Int, transition: SchedulerSwitch)
  case migrated(from: Int, to: Int, transition: SchedulerSwitch)
  case rejected(SchedulerWakeRejection)
}

public enum SchedulerDeadlineRejection: Equatable, Sendable {
  case invalidRequest
  case invalidCPU
  case unknownThread
  case ambiguousThread
  case admissionRejected
  case ledgerRejected
  case queueRejected
  case removalRejected
}

public enum SchedulerDeadlineMutationOutcome: Equatable, Sendable {
  case admitted(cpu: Int)
  case reclassified(cpu: Int, transition: SchedulerSwitch)
  case removed(cpu: Int, transition: SchedulerSwitch)
  case rejected(SchedulerDeadlineRejection)
}

/// SMP wake-time load balancing composition. The coordinator owns neither
/// the per-CPU hearts nor their machine frames. Its exact contract is the
/// section 12.8 wake routing order: find the sleeping or suspended thread's
/// present queue, marshal every heart's live idle/load state into placement
/// offers, choose a CPU under section 12.6, migrate exact run-queue state
/// when the choice differs, move the deadline ledger reservation with it,
/// and only then wake the thread on the selected CPU.
///
/// The caller holds the scheduler composition lock and every per-CPU queue
/// lock in a fixed order across the whole operation and uses one monotonic
/// timestamp. `scratch` must have room for one `CpuOffer` per CPU; its first
/// `count` elements are overwritten. `jobUsedPpb` excludes the reservation
/// being migrated, matching the run-queue migration preflight contract.
/// `migrateMachineFrame` is called before queue state is disturbed when a
/// sleeping thread changes CPU; false must mean the frame ownership was left
/// unchanged. Suspended threads have no machine frame to migrate.
public struct SchedulerSMPCoordinator<Machine: SchedulerMachine>: ~Copyable, @unchecked Sendable {
  private let cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>
  public let hasEfficiencyCores: Bool

  public init?(cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>) {
    guard !cpus.isEmpty else { return nil }
    var efficiency = false
    for i in cpus.indices {
      guard cpus[i].capacity != 0, cpus[i].cluster != .max else { return nil }
      efficiency = efficiency || cpus[i].efficiency
      for j in (i + 1)..<cpus.count where cpus[i].heart == cpus[j].heart { return nil }
    }
    self.cpus = cpus
    hasEfficiencyCores = efficiency
  }

  public var count: Int { cpus.count }

  private func deadlineRejection(_ reason: SchedulerDeadlineRejection) -> SchedulerDeadlineMutationOutcome {
    .rejected(reason)
  }

  private func residentCPU(of thread: UInt64) -> Int?? {
    var found: Int?
    for i in cpus.indices {
      guard cpus[i].heart.pointee.residence(of: thread) != .absent else { continue }
      if found != nil { return nil }
      found = i
    }
    return .some(found)
  }

  /// Apply one work interval's current boost decision to every member on its
  /// resident CPU. Validation of membership and residency is complete before
  /// the first queue mutation; the caller holds the composition and interval
  /// locks, so the second pass cannot observe different residency. Applying
  /// an inactive or completed interval clears the boost it previously raised.
  @discardableResult
  public borrowing func applyWorkIntervalBoosts(
    _ interval: borrowing WorkInterval, now: UInt64
  ) -> Bool {
    var valid = true
    interval.forEachMember { thread in
      guard valid else { return }
      guard let location = residentCPU(of: thread), location != nil else {
        valid = false
        return
      }
    }
    guard valid else { return false }
    var applied = true
    interval.forEachMember { thread in
      guard applied, let location = residentCPU(of: thread), let cpu = location else {
        applied = false
        return
      }
      let needed = interval.boostNeeded(thread, now: now)
      if !cpus[cpu].heart.pointee.propagateWorkIntervalBoost(thread, enabled: needed, now: now) {
        applied = false
      }
    }
    return applied
  }

  /// Normalized frequency demand one active work interval places on a cluster
  /// at `now`. The interval's estimate is shared group work, so every member
  /// has the same time-critical demand; finding one resident member in the
  /// selected cluster is sufficient and a maximum across members would only
  /// repeat that value. Members absent from this cluster contribute nothing:
  /// they cannot consume this cluster's frequency. Unknown members are not
  /// errors here because this is a frequency observation rather than a queue
  /// mutation; they simply have no resident execution to provision. Only the
  /// selected cluster is searched, keeping a per-cluster frequency update
  /// independent of the size of every other cluster. An unknown cluster fails
  /// closed.
  public borrowing func workIntervalFrequencyDemand(
    cluster: UInt32, interval: borrowing WorkInterval, now: UInt64
  ) -> UInt32? {
    guard cluster != .max else { return nil }
    var sawCluster = false
    for i in cpus.indices where cpus[i].cluster == cluster { sawCluster = true }
    guard sawCluster else { return nil }

    var representative = UInt64(0)
    interval.forEachMember { thread in
      if representative == 0 { representative = thread }
    }
    guard representative != 0 else { return 0 }
    let demand = interval.frequencyDemandPpb(representative, now: now)
    guard demand != 0 else { return 0 }

    var found = false
    for i in cpus.indices where cpus[i].cluster == cluster && !found {
      // Scan each fixed CPU slot table once. Only occupied resident IDs cost
      // an interval membership lookup; asking every member against every CPU
      // would multiply the scan by empty or unrelated slots.
      cpus[i].heart.pointee.forEachOccupiedSlot { resident in
        if !found, interval.frequencyDemandPpb(resident, now: now) != 0 {
          found = true
        }
      }
    }
    return found ? demand : 0
  }

  /// Maximum platform frequency boost among the scheduling contexts currently
  /// running on CPUs in one cluster. The maximum, rather than a sum, is the
  /// urgency floor: concurrent running threads already appear in measured
  /// cluster utilization, while summing equal QoS boosts would provision the
  /// same latency-sensitive class more aggressively merely because it had
  /// more parallelism. Sleeping or ready residents contribute nothing until
  /// they actually run. An unknown class or unknown cluster fails closed.
  public borrowing func runningFrequencyBoost(
    cluster: UInt32, now: UInt64, policy: FrequencyBoostPolicy
  ) -> UInt32? {
    guard cluster != .max else { return nil }
    var sawCluster = false
    var result = UInt32(0)
    for i in cpus.indices where cpus[i].cluster == cluster {
      sawCluster = true
      guard let qos = cpus[i].heart.pointee.runningEffectiveClass(now: now) else { continue }
      guard let boost = policy.boost(for: qos) else { return nil }
      result = max(result, boost)
    }
    return sawCluster ? result : nil
  }

  /// Compose the cluster frequency governor's utilization input with the
  /// boost of the contexts running at `now`. The caller owns busy/elapsed
  /// accounting-window measurement and applies the returned operating point
  /// to the cluster's frequency hardware. Failure in either input leaves the
  /// governor's accepted selection unchanged.
  @discardableResult
  public borrowing func updateClusterFrequencyGovernor(
    cluster: UInt32, now: UInt64, busyNS: UInt64, elapsedNS: UInt64,
    workIntervalPpb: UInt32, points: UnsafeBufferPointer<FrequencyPoint>,
    thermalCeilingHz: UInt64, boostPolicy: FrequencyBoostPolicy,
    governor: inout ClusterFrequencyGovernor
  ) -> Int? {
    guard let boost = runningFrequencyBoost(cluster: cluster, now: now, policy: boostPolicy)
    else { return nil }
    return governor.update(
      busyNS: busyNS, elapsedNS: elapsedNS, qosBoostPpb: boost,
      workIntervalPpb: workIntervalPpb, points: points, thermalCeilingHz: thermalCeilingHz)
  }

  /// Compose one active work interval directly into the frequency governor.
  /// With several concurrent intervals, the caller takes the maximum of this
  /// demand across them before update; this overload is the single-interval
  /// fast path and otherwise exactly the primitive composition above.
  @discardableResult
  public borrowing func updateClusterFrequencyGovernor(
    cluster: UInt32, now: UInt64, busyNS: UInt64, elapsedNS: UInt64,
    workInterval: borrowing WorkInterval, points: UnsafeBufferPointer<FrequencyPoint>,
    thermalCeilingHz: UInt64, boostPolicy: FrequencyBoostPolicy,
    governor: inout ClusterFrequencyGovernor
  ) -> Int? {
    guard let demand = workIntervalFrequencyDemand(
      cluster: cluster, interval: workInterval, now: now)
    else { return nil }
    return updateClusterFrequencyGovernor(
      cluster: cluster, now: now, busyNS: busyNS, elapsedNS: elapsedNS,
      workIntervalPpb: demand, points: points, thermalCeilingHz: thermalCeilingHz,
      boostPolicy: boostPolicy, governor: &governor)
  }

  /// Admit a suspended deadline thread onto one explicit CPU while keeping
  /// the cluster ledger and per-CPU queue exactly paired. The job inputs are
  /// the job-side total excluding this new reservation and its tightest
  /// inherited cap. Cluster charging precedes queue creation; queue failure
  /// releases exactly that charge. Job-object charging remains the caller's
  /// cross-package transaction under the same composition lock.
  public borrowing func createDeadline(
    thread: UInt64, cpu: Int, budget: UInt64, period: UInt64, deadline: UInt64,
    priority: Int = 0, slice: UInt64 = 3_000_000,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0, cpus.indices.contains(cpu) else {
      return deadlineRejection(thread == 0 ? .invalidRequest : .invalidCPU)
    }
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else { return deadlineRejection(.invalidRequest) }
    guard ledger.admit(
      request, into: cpus[cpu].cluster,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return deadlineRejection(.admissionRejected) }
    guard cpus[cpu].heart.pointee.createDeadline(
      id: thread, budget: budget, period: period, deadline: deadline,
      priority: priority, slice: slice,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[cpu].cluster) ?? 0)
    else {
      _ = ledger.release(request, from: cpus[cpu].cluster)
      return deadlineRejection(.queueRejected)
    }
    return .admitted(cpu: cpu)
  }

  /// Replace a deadline reservation with matching cluster-ledger accounting.
  /// Both queue admission and ledger replacement are preflighted before any
  /// mutation. The job inputs exclude the reservation being replaced.
  public borrowing func reclassifyDeadline(
    thread: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0 else { return deadlineRejection(.invalidRequest) }
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else { return deadlineRejection(.invalidRequest) }
    guard let location = residentCPU(of: thread) else {
      return deadlineRejection(.ambiguousThread)
    }
    guard let cpu = location else { return deadlineRejection(.unknownThread) }
    guard let old = cpus[cpu].heart.pointee.realtimeReservationPpb(of: thread) else {
      return deadlineRejection(.unknownThread)
    }
    guard cpus[cpu].heart.pointee.canReclassifyDeadline(
      thread, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[cpu].cluster) ?? 0),
      ledger.canReplace(
        old, with: request, in: cpus[cpu].cluster,
        jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return deadlineRejection(.admissionRejected) }
    guard ledger.replace(
      old, with: request, in: cpus[cpu].cluster,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return deadlineRejection(.ledgerRejected) }
    guard cpus[cpu].heart.pointee.reclassifyDeadline(
      thread, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[cpu].cluster) ?? 0)
    else {
      _ = ledger.replace(
        request, with: old, in: cpus[cpu].cluster,
        jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
      return deadlineRejection(.queueRejected)
    }
    let transition = cpus[cpu].heart.pointee.dispatch(now: now)
    return .reclassified(cpu: cpu, transition: transition)
  }

  /// Change a live thread's non-realtime base class, revoking any deadline
  /// reservation first. The queue repays the reservation before the cluster
  /// ledger releases it, matching teardown order; the redispatch happens only
  /// after both accounting records agree. Job-object release remains the
  /// caller's cross-package transaction under the same composition lock.
  public borrowing func reclassify(
    thread: UInt64, qos: UInt8, now: UInt64,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0, (SchedClass.background...SchedClass.interactive).contains(qos) else {
      return deadlineRejection(.invalidRequest)
    }
    guard let location = residentCPU(of: thread) else {
      return deadlineRejection(.ambiguousThread)
    }
    guard let cpu = location else { return deadlineRejection(.unknownThread) }
    guard let reservation = cpus[cpu].heart.pointee.realtimeReservationPpb(of: thread) else {
      return deadlineRejection(.unknownThread)
    }
    guard reservation == 0 || ledger.canRelease(reservation, from: cpus[cpu].cluster) else {
      return deadlineRejection(.ledgerRejected)
    }
    guard cpus[cpu].heart.pointee.canReclassify(thread, qos: qos, now: now),
      cpus[cpu].heart.pointee.reclassify(thread, qos: qos, now: now)
    else { return deadlineRejection(.queueRejected) }
    if reservation != 0 {
      _ = ledger.release(reservation, from: cpus[cpu].cluster)
    }
    let transition = cpus[cpu].heart.pointee.dispatch(now: now)
    return .reclassified(cpu: cpu, transition: transition)
  }

  /// Remove a thread and release its exact cluster reservation. Ledger
  /// release is preflighted before queue removal, so an inconsistent ledger
  /// cannot orphan the queue state; under the composition lock the release
  /// after successful removal cannot fail.
  public borrowing func removeThread(
    _ thread: UInt64, now: UInt64, ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0 else { return deadlineRejection(.invalidRequest) }
    guard let location = residentCPU(of: thread) else {
      return deadlineRejection(.ambiguousThread)
    }
    guard let cpu = location else { return deadlineRejection(.unknownThread) }
    guard let reservation = cpus[cpu].heart.pointee.realtimeReservationPpb(of: thread) else {
      return deadlineRejection(.unknownThread)
    }
    guard reservation == 0 || ledger.canRelease(reservation, from: cpus[cpu].cluster) else {
      return deadlineRejection(.ledgerRejected)
    }
    guard let transition = cpus[cpu].heart.pointee.remove(thread, now: now) else {
      return deadlineRejection(.removalRejected)
    }
    if reservation != 0 {
      _ = ledger.release(reservation, from: cpus[cpu].cluster)
    }
    return .removed(cpu: cpu, transition: transition)
  }

  private func rejection(_ reason: SchedulerWakeRejection) -> SchedulerWakeOutcome {
    .rejected(reason)
  }

  /// Wake one sleeping or suspended thread on the CPU selected by section
  /// 12.6. Ready, running, receiving and serving threads are not wakeable;
  /// their queue state remains untouched. CPUs that cannot import the exact
  /// migration or cannot hold its deadline reservation are excluded before
  /// ranking, so admission failure does not leave the thread without the
  /// next-best legal CPU.
  public borrowing func wake(
    thread: UInt64, now: UInt64, job: UInt64, requiredFeatures: UInt64,
    demand: UInt32, jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    scratch: UnsafeMutableBufferPointer<CpuOffer>,
    ledger: inout DeadlineClusterLedger,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerWakeOutcome {
    guard thread != 0, job != 0 else { return rejection(.invalidRequest) }
    guard environments.count == cpus.count, scratch.count >= cpus.count else {
      return rejection(.invalidConfiguration)
    }

    var sourceCPU: Int?
    var sourceResidence = SchedulerThreadResidence.absent
    for i in cpus.indices {
      let residence = cpus[i].heart.pointee.residence(of: thread)
      guard residence != .absent else { continue }
      guard sourceCPU == nil else { return rejection(.ambiguousThread) }
      sourceCPU = i
      sourceResidence = residence
    }
    guard let source = sourceCPU else { return rejection(.unknownThread) }
    guard sourceResidence == .sleeping || sourceResidence == .suspended else {
      return rejection(.notRunnable(cpu: source))
    }
    guard let migration = cpus[source].heart.pointee.migrationSnapshot(thread, now: now) else {
      return rejection(.snapshotFailed(cpu: source))
    }

    let reservation = migration.realtimeReservationPpb
    for i in cpus.indices {
      let environment = environments[i]
      var available = environment.online
      if available, i != source {
        available = cpus[i].heart.pointee.canImportMigration(
          migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
          entitled: entitled, clusterCapacityPpb: ledger.capacityPpb(of: cpus[i].cluster) ?? 0)
        if available, reservation != 0 {
          available = ledger.canMove(
            reservation, from: cpus[source].cluster, to: cpus[i].cluster)
        }
      }
      scratch[i] = CpuOffer(
        online: available,
        features: cpus[i].features,
        capacity: cpus[i].capacity,
        energy: cpus[i].energy,
        load: cpus[i].heart.pointee.runnableLoad,
        efficiency: cpus[i].efficiency,
        idle: cpus[i].heart.pointee.running == 0,
        thermalHeadroom: environment.thermalHeadroom,
        runningSiblingJob: environment.runningSiblingJob,
        isolatedSiblings: cpus[i].isolatedSiblings)
    }

    let offers = UnsafeBufferPointer(rebasing: scratch[..<cpus.count])
    guard let destination = selectWakeCPU(
      offers, required: requiredFeatures, job: job,
      qos: migration.effectiveSchedulingClass, demand: demand,
      haveEfficiency: hasEfficiencyCores)
    else { return rejection(.noEligibleCPU) }

    if destination == source {
      guard let transition = cpus[source].heart.pointee.wake(thread, now: now) else {
        return rejection(.wakeRejected(cpu: source))
      }
      return .woke(cpu: source, transition: transition)
    }

    let movesMachineFrame = sourceResidence == .sleeping
    if movesMachineFrame && !migrateMachineFrame(thread, source, destination) {
      return rejection(.machineFrameMigrationFailed(from: source, to: destination))
    }

    guard cpus[source].heart.pointee.exportMigration(migration, now: now) else {
      if movesMachineFrame { _ = migrateMachineFrame(thread, destination, source) }
      return rejection(.queueMigrationFailed(from: source, to: destination))
    }
    guard cpus[destination].heart.pointee.importMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
      entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[destination].cluster) ?? 0) != nil
    else {
      _ = cpus[source].heart.pointee.importMigration(
        migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
        entitled: entitled, clusterCapacityPpb: ledger.capacityPpb(of: cpus[source].cluster) ?? 0)
      if movesMachineFrame { _ = migrateMachineFrame(thread, destination, source) }
      return rejection(.queueMigrationFailed(from: source, to: destination))
    }
    if reservation != 0 {
      // The composition lock makes this exact move impossible to fail after
      // the preflight above; mirror pull migration and keep the ledger move
      // after the destination queue owns the reservation.
      _ = ledger.move(reservation, from: cpus[source].cluster, to: cpus[destination].cluster)
    }

    guard let transition = cpus[destination].heart.pointee.wake(thread, now: now) else {
      return rejection(.wakeRejected(cpu: destination))
    }
    return .migrated(from: source, to: destination, transition: transition)
  }

  private func balanceRejection(_ reason: SchedulerBalanceRejection) -> SchedulerBalanceOutcome {
    .rejected(reason)
  }

  /// Pull one dispatcher-selected ready thread into an idle CPU. Donor order
  /// is section 12.8's cluster-first then system-wide order, skipping empty
  /// queues. The destination's hard placement, run-queue import capacity and
  /// deadline-ledger capacity are all preflighted before machine-frame
  /// ownership or queue state changes. `migrateMachineFrame` is called before
  /// export; false must mean frame ownership was left unchanged. The caller
  /// holds the scheduler composition lock and every per-CPU queue lock in a
  /// fixed order, and `queueScratch` must have room for one element per CPU.
  public borrowing func pullIntoIdleCPU(
    _ idleCPU: Int, now: UInt64,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    queueScratch: UnsafeMutableBufferPointer<CpuRunQueue>,
    ledger: inout DeadlineClusterLedger,
    placement: (UInt64, BootstrapCPU.Migration) -> SchedulerThreadPlacement,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerBalanceOutcome {
    guard cpus.indices.contains(idleCPU), environments.count == cpus.count,
      queueScratch.count >= cpus.count
    else { return balanceRejection(.invalidConfiguration) }
    guard environments[idleCPU].online else {
      return balanceRejection(.destinationRejected(cpu: idleCPU))
    }
    guard cpus[idleCPU].heart.pointee.running == 0 else {
      return balanceRejection(.destinationNotIdle(cpu: idleCPU))
    }

    for i in cpus.indices {
      queueScratch[i] = CpuRunQueue(
        cluster: cpus[i].cluster, load: cpus[i].heart.pointee.runnableLoad,
        online: environments[i].online)
    }
    let queues = UnsafeBufferPointer(rebasing: queueScratch[..<cpus.count])
    guard let source = pullCandidateForIdleCPU(queues, idleCPU: idleCPU) else {
      return balanceRejection(.noBalancingCandidate)
    }
    guard let thread = cpus[source].heart.pointee.readyMigrationCandidate(now: now) else {
      return balanceRejection(.noMigratableThread(cpu: source))
    }
    guard let migration = cpus[source].heart.pointee.migrationSnapshot(thread, now: now),
      migration.isReady
    else { return balanceRejection(.snapshotFailed(cpu: source)) }

    let threadPlacement = placement(thread, migration)
    guard threadPlacement.job != 0 else { return balanceRejection(.invalidPlacement) }
    let environment = environments[idleCPU]
    let destinationOffer = CpuOffer(
      online: environment.online,
      features: cpus[idleCPU].features,
      capacity: cpus[idleCPU].capacity,
      energy: cpus[idleCPU].energy,
      load: cpus[idleCPU].heart.pointee.runnableLoad,
      efficiency: cpus[idleCPU].efficiency,
      idle: cpus[idleCPU].heart.pointee.running == 0,
      thermalHeadroom: environment.thermalHeadroom,
      runningSiblingJob: environment.runningSiblingJob,
      isolatedSiblings: cpus[idleCPU].isolatedSiblings)
    guard cpuEligible(
      destinationOffer, threadPlacement.requiredFeatures, threadPlacement.job,
      migration.effectiveSchedulingClass, 0, hasEfficiencyCores)
    else { return balanceRejection(.destinationRejected(cpu: idleCPU)) }

    let reservation = migration.realtimeReservationPpb
    guard cpus[idleCPU].heart.pointee.canImportMigration(
      migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
      jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[idleCPU].cluster) ?? 0),
      reservation == 0
        || ledger.canMove(reservation, from: cpus[source].cluster, to: cpus[idleCPU].cluster)
    else { return balanceRejection(.destinationRejected(cpu: idleCPU)) }

    guard migrateMachineFrame(thread, source, idleCPU) else {
      return balanceRejection(.machineFrameMigrationFailed(from: source, to: idleCPU))
    }
    guard cpus[source].heart.pointee.exportMigration(migration, now: now) else {
      _ = migrateMachineFrame(thread, idleCPU, source)
      return balanceRejection(.queueMigrationFailed(from: source, to: idleCPU))
    }
    guard let transition = cpus[idleCPU].heart.pointee.importMigration(
      migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
      jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[idleCPU].cluster) ?? 0)
    else {
      _ = cpus[source].heart.pointee.importMigration(
        migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
        jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
        clusterCapacityPpb: ledger.capacityPpb(of: cpus[source].cluster) ?? 0)
      _ = migrateMachineFrame(thread, idleCPU, source)
      return balanceRejection(.queueMigrationFailed(from: source, to: idleCPU))
    }
    if reservation != 0 {
      _ = ledger.move(reservation, from: cpus[source].cluster, to: cpus[idleCPU].cluster)
    }
    return .migrated(thread: thread, from: source, to: idleCPU, transition: transition)
  }

  /// Move one dispatcher-selected ready thread from the busiest CPU in a
  /// cluster to the best lower-load CPU in that same cluster. The caller owns
  /// the balance period. One invocation moves at most one exact migration
  /// snapshot; running threads remain on their CPU because their live machine
  /// frame cannot be represented as run-queue state. `migrateMachineFrame`
  /// moves the quiesced ready frame before export; false must mean ownership
  /// was left unchanged. Both scratch buffers need one element per CPU and
  /// are overwritten through `count`.
  public borrowing func balanceCluster(
    _ cluster: UInt32, now: UInt64,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    queueScratch: UnsafeMutableBufferPointer<CpuRunQueue>,
    offerScratch: UnsafeMutableBufferPointer<CpuOffer>,
    ledger: inout DeadlineClusterLedger,
    placement: (UInt64, BootstrapCPU.Migration) -> SchedulerThreadPlacement,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerBalanceOutcome {
    guard cluster != .max, environments.count == cpus.count,
      queueScratch.count >= cpus.count, offerScratch.count >= cpus.count
    else { return balanceRejection(.invalidConfiguration) }

    for i in cpus.indices {
      queueScratch[i] = CpuRunQueue(
        cluster: cpus[i].cluster, load: cpus[i].heart.pointee.runnableLoad,
        online: environments[i].online)
    }
    let queues = UnsafeBufferPointer(rebasing: queueScratch[..<cpus.count])
    guard let source = busiestPullCandidate(queues, cluster: cluster, excluding: -1),
      queues[source].load != 0
    else { return balanceRejection(.noBalancingCandidate) }
    guard let thread = cpus[source].heart.pointee.readyMigrationCandidate(now: now) else {
      return balanceRejection(.noMigratableThread(cpu: source))
    }
    guard let migration = cpus[source].heart.pointee.migrationSnapshot(thread, now: now) else {
      return balanceRejection(.snapshotFailed(cpu: source))
    }

    let threadPlacement = placement(thread, migration)
    guard threadPlacement.job != 0 else { return balanceRejection(.invalidPlacement) }
    let reservation = migration.realtimeReservationPpb
    for i in cpus.indices {
      let environment = environments[i]
      var available = environment.online
      if available, i != source {
        available = cpus[i].heart.pointee.canImportMigration(
          migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
          jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
          clusterCapacityPpb: ledger.capacityPpb(of: cpus[i].cluster) ?? 0)
        if available, reservation != 0 {
          available = ledger.canMove(
            reservation, from: cpus[source].cluster, to: cpus[i].cluster)
        }
      }
      offerScratch[i] = CpuOffer(
        online: available,
        features: cpus[i].features,
        capacity: cpus[i].capacity,
        energy: cpus[i].energy,
        load: cpus[i].heart.pointee.runnableLoad,
        efficiency: cpus[i].efficiency,
        idle: cpus[i].heart.pointee.running == 0,
        thermalHeadroom: environment.thermalHeadroom,
        runningSiblingJob: environment.runningSiblingJob,
        isolatedSiblings: cpus[i].isolatedSiblings)
    }

    let offers = UnsafeBufferPointer(rebasing: offerScratch[..<cpus.count])
    guard let plan = periodicClusterMigrationPlan(
      queues, cpus: offers, cluster: cluster, required: threadPlacement.requiredFeatures,
      job: threadPlacement.job, qos: migration.effectiveSchedulingClass,
      demand: threadPlacement.demand, haveEfficiency: hasEfficiencyCores),
      plan.source == source
    else { return balanceRejection(.noUsefulMigration) }
    let destination = plan.destination

    guard cpus[destination].heart.pointee.canImportMigration(
      migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
      jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[destination].cluster) ?? 0),
      reservation == 0
        || ledger.canMove(reservation, from: cpus[source].cluster, to: cpus[destination].cluster)
    else { return balanceRejection(.destinationRejected(cpu: destination)) }
    guard migrateMachineFrame(thread, source, destination) else {
      return balanceRejection(.machineFrameMigrationFailed(from: source, to: destination))
    }
    guard cpus[source].heart.pointee.exportMigration(migration, now: now) else {
      _ = migrateMachineFrame(thread, destination, source)
      return balanceRejection(.queueMigrationFailed(from: source, to: destination))
    }
    guard let transition = cpus[destination].heart.pointee.importMigration(
      migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
      jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[destination].cluster) ?? 0)
    else {
      _ = cpus[source].heart.pointee.importMigration(
        migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
        jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
        clusterCapacityPpb: ledger.capacityPpb(of: cpus[source].cluster) ?? 0)
      _ = migrateMachineFrame(thread, destination, source)
      return balanceRejection(.queueMigrationFailed(from: source, to: destination))
    }
    if reservation != 0 {
      _ = ledger.move(reservation, from: cpus[source].cluster, to: cpus[destination].cluster)
    }
    return .migrated(thread: thread, from: source, to: destination, transition: transition)
  }

}
