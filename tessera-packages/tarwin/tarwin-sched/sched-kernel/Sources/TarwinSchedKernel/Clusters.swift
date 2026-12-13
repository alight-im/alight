import KCore
import TarwinSched
import TarwinSchedEnergy
import TarwinTime

// The periodic work of a cluster (Tarwin.md sections 12.7 rule 1 and 12.8):
// one round of balancing among its processors and one frequency pass, at
// most once in `policy.clusterPeriodNS`.
//
// There is no tick behind it (sections 12.7 rule 2 and 17.2 rule 3). A pass
// is armed only while it has something to do: a processor of the cluster
// has a thread waiting behind the one it runs, or something a frequency
// depends on changed (a processor of the cluster switched threads, a
// migration or work-interval object changed demand ownership, or the
// platform said so) and the last pass had not yet found the frequency at
// rest. An armed pass is carried by the timer of one processor of the
// cluster that runs a thread, the carrier, and never by an idle one; any
// processor of the cluster that takes an interrupt once the pass is due
// runs it. A processor that runs one thread, in a cluster where nothing
// changes, is left alone.
//
// For every `unsafe` in this file: the storage is what `compose` laid out
// for `cpuCount` processors and `clusterCount` clusters; a processor index
// comes from the platform or from the cluster lists `compose` linked and is
// below `cpuCount`; a cluster index is a processor's, below `clusterCount`;
// all of it is read and written under the scheduler lock, which every
// caller here holds.

/// The cluster's frequency hardware, as the platform has it.
struct PlatformFrequencyHardware<Platform: KernelSchedulerPlatform>: SchedulerFrequencyHardware {
  @_semantics("tarwin.context.any")
  init() {}

  @_semantics("tarwin.context.any")
  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    Platform.requestFrequency(cluster: cluster, hz: hz, now: now)
  }
}

/// What one thermal-pressure reaction did in the kernel scheduler. The
/// frequency pass is first because section 26.4 caps a cluster's frequency
/// before restricting its work; `frequency` is nil only when the platform
/// publishes no operating points for the cluster. The runtime caps are then
/// installed on every CPU of the cluster in the same scheduler-lock
/// serialization, so no thread can observe the looser class policy beside
/// the newer thermal ceiling.
public struct KernelThermalReactionStep: Equatable, Sendable {
  public let frequency: ClusterFrequencyStep?
  public let throttle: SchedulerClusterThrottleStep

  @_semantics("tarwin.context.any")
  public init(frequency: ClusterFrequencyStep?, throttle: SchedulerClusterThrottleStep) {
    self.frequency = frequency
    self.throttle = throttle
  }
}

/// What one pressure-driven thermal reaction did in the kernel scheduler.
/// `reaction` is the final enforcement state: `measuredLevel` remains the
/// pressure the power/thermal composer reported while `level` may have
/// escalated because positive frequency enforcement evidence was absent.
/// `effectiveFrequencyCeilingHz` is the ceiling the frequency pass actually
/// used, the lower of the reaction ceiling and the platform's independent
/// ceiling. The runtime caps are installed after the final frequency pass,
/// inside the same scheduler-lock serialization.
public struct KernelThermalPressureStep: Equatable, Sendable {
  public let reaction: ClusterThermalReaction
  public let effectiveFrequencyCeilingHz: UInt64
  public let frequency: ClusterFrequencyStep
  public let throttle: SchedulerClusterThrottleStep

  @_semantics("tarwin.context.any")
  public init(
    reaction: ClusterThermalReaction, effectiveFrequencyCeilingHz: UInt64,
    frequency: ClusterFrequencyStep, throttle: SchedulerClusterThrottleStep
  ) {
    self.reaction = reaction
    self.effectiveFrequencyCeilingHz = effectiveFrequencyCeilingHz
    self.frequency = frequency
    self.throttle = throttle
  }
}

extension KernelScheduler {
  // Invariant: The storage and the indices are as this file's header
  // states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  func clusterRecord(of cpu: Int) -> UnsafeMutablePointer<KernelSchedulerCluster> {
    unsafe clusters + processor(cpu).pointee.cluster
  }

  /// Strongest frequency named by one operating-point table. The ladder's
  /// fractions are of the machine's fastest point, not of any storage order.
  // Invariant: `points` is read only at indices of its own `indices`.
  @_semantics("tarwin.context.any")
  func maximumFrequencyHz(of points: UnsafeBufferPointer<FrequencyPoint>) -> UInt64 {
    var maximum = UInt64(0)
    let pointCount = points.count
    for index in 0..<pointCount {
      maximum = max(maximum, unsafe points[index].hz)
    }
    return maximum
  }

  /// The ceiling the cluster's persistent pressure reaction still imposes
  /// on the table, or nil when no pressure-driven reaction is active. The
  /// ladder is a fraction of the strongest coordinated frequency rather than
  /// a fixed firmware hertz value, so replacement operating-point firmware
  /// changes the scale to which the unchanged reaction applies.
  // Invariant: as this file's header; `points` is read only at its own
  // indices and the ladder was validated at construction.
  @_semantics("tarwin.context.any")
  func thermalPressureCeilingHz(
    _ cluster: UnsafeMutablePointer<KernelSchedulerCluster>,
    points: UnsafeBufferPointer<FrequencyPoint>
  ) -> UInt64? {
    guard let level = unsafe cluster.pointee.thermalEnforcementLevel,
      let ladder = unsafe cluster.pointee.thermalLadder,
      unsafe cluster.pointee.thermalThrottleWindowNS != 0
    else { return nil }
    let maximum = unsafe maximumFrequencyHz(of: points)
    guard maximum != 0 else { return nil }
    return clusterThermalReaction(
      level: level, ladder: ladder, maximumFrequencyHz: maximum,
      windowNS: unsafe cluster.pointee.thermalThrottleWindowNS)?.frequencyCeilingHz
  }

  /// Combine the platform's independent dynamic ceiling with the persistent
  /// pressure reaction. Both are mandatory machine evidence; the lower one
  /// governs the frequency pass.
  // Invariant: as `thermalPressureCeilingHz`.
  @_semantics("tarwin.context.any")
  func effectiveThermalCeilingHz(
    _ cluster: UnsafeMutablePointer<KernelSchedulerCluster>,
    points: UnsafeBufferPointer<FrequencyPoint>, platformCeilingHz: UInt64
  ) -> UInt64 {
    guard let pressure = unsafe thermalPressureCeilingHz(cluster, points: points)
    else { return platformCeilingHz }
    return min(platformCeilingHz, pressure)
  }

  /// The complete ceiling a wake-energy evaluation must use for `cluster`.
  /// The platform ceiling remains authoritative on its own outside the
  /// composed clusters or when no operating-point table exists; inside the
  /// scheduler's frequency machine it is intersected with the persistent
  /// pressure reaction by `effectiveThermalCeilingHz`.
  // Invariant: as this file's header; `cluster` is checked before the
  // cluster record is indexed.
  @_semantics("tarwin.context.any")
  func wakeThermalCeilingHz(cluster: UInt32) -> UInt64 {
    let platform = Platform.thermalCeilingHz(cluster: cluster)
    guard cluster < UInt32(clusterCount) else { return platform }
    let record = unsafe clusters + Int(cluster)
    guard unsafe record.pointee.id == cluster,
      unsafe record.pointee.thermalLadder != nil,
      let domain = Platform.frequencyDomain(cluster: cluster)
    else { return platform }
    return unsafe effectiveThermalCeilingHz(
      record, points: domain.points, platformCeilingHz: platform)
  }

  /// Evaluate one CPU's exact wake-energy evidence under the same effective
  /// thermal ceiling the frequency machine enforces. Without this bridge a
  /// persistent pressure reaction would lower frequency while wake placement
  /// still costed the uncapped performance states.
  // Invariant: as this file's header; called only under the scheduler lock.
  @_semantics("tarwin.context.any")
  func wakeEnergyEvaluation(cpu: Int, demandPpb: UInt32) -> SchedulerWakeEnergyEvaluation? {
    Platform.wakeEnergyEvaluation(
      cpu: cpu, demandPpb: demandPpb,
      thermalCeilingHzForCluster: { cluster in wakeThermalCeilingHz(cluster: cluster) })
  }

  /// Publish the cluster's exact placement headroom to every member CPU.
  /// Positive evidence requires all of section 12.6's facts at once: the
  /// platform itself reports no thermal constraint, frequency hardware has
  /// accepted a point that is in force now, that point is inside the present
  /// ceiling, the ceiling leaves the whole operating range available, and no
  /// thermal runtime cap is active. A missing frequency table, a refused or
  /// still-pending request and a class cap are all negative evidence. This
  /// deliberately starts negative at boot: a performance core must never
  /// attract discretionary Utility work merely because no frequency pass has
  /// had time to prove the machine cool.
  // Invariant: as this file's header; the cluster's processor list links
  // only valid member indices and the environment storage is exclusive under
  // the scheduler lock.
  @_semantics("tarwin.context.any")
  func publishThermalHeadroom(
    _ cluster: UnsafeMutablePointer<KernelSchedulerCluster>,
    points: UnsafeBufferPointer<FrequencyPoint>?, now: UInt64, ceiling: UInt64
  ) {
    var enforced = false
    if unsafe cluster.pointee.propagatedThermalEnforcement {
      // A propagated decision already contains the composition's exact
      // frequency-enforcement evidence. The scheduler must not replace it
      // with the older inference from its local requested-point state while
      // the propagation owner is still responsible for refreshing that
      // evidence.
      enforced = unsafe cluster.pointee.propagatedThermalHeadroom
    } else if let points = unsafe points {
      let pointCount = points.count
      if pointCount != 0, unsafe !cluster.pointee.runtimeCapsActive {
        var maximum = UInt64(0)
        for index in points.indices {
          maximum = max(maximum, unsafe points[index].hz)
        }
        if ceiling >= maximum,
          let point = unsafe cluster.pointee.frequency.requestedPoint,
          point >= 0, point < pointCount,
          unsafe cluster.pointee.frequency.effectiveAt <= now
        {
          enforced = unsafe points[point].hz <= ceiling
        }
      }
    }
    var cpu = unsafe cluster.pointee.firstCPU
    while cpu >= 0 {
      let platformHeadroom = unsafe processor(cpu).pointee.platformThermalHeadroom
      let headroom = enforced && platformHeadroom
      let old = unsafe environments[cpu]
      if old.thermalHeadroom != headroom {
        unsafe environments[cpu] = SchedulerCPUEnvironment(
          online: old.online, thermalHeadroom: headroom,
          runningSiblingJob: old.runningSiblingJob)
      }
      cpu = unsafe processor(cpu).pointee.nextInCluster
    }
  }

  /// The periodic work of the cluster a processor belongs to: its counts,
  /// its frequency governor and what its hardware last accepted.
  // Invariant: as this file's header; `cpu` is checked.
  @_semantics("tarwin.context.any")
  public func clusterCounts(of cpu: Int) -> KernelSchedulerCluster? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let mask = enter()
    defer { leave(mask) }
    return unsafe clusterRecord(of: cpu).pointee
  }

  /// Give the cluster's pass to a processor of it that runs a thread, and
  /// tell that processor, whose timer then carries it. With none, the pass
  /// waits for the first processor that runs one.
  // Invariant: as this file's header.
  @_semantics("tarwin.context.any")
  func seekCarrier(_ cluster: UnsafeMutablePointer<KernelSchedulerCluster>, from here: Int) {
    var cpu = unsafe cluster.pointee.firstCPU
    while cpu >= 0 {
      if unsafe heart(cpu).pointee.running != 0 {
        unsafe cluster.pointee.carrier = cpu
        notify(cpu, from: here)
        return
      }
      cpu = unsafe processor(cpu).pointee.nextInCluster
    }
  }

  /// Arm the cluster's pass, one period after the last, when it is not
  /// armed, and make sure a processor carries it.
  // Invariant: as this file's header.
  @_semantics("tarwin.context.any")
  func armClusterPass(
    _ cluster: UnsafeMutablePointer<KernelSchedulerCluster>, now: UInt64, from here: Int
  ) {
    guard unsafe cluster.pointee.nextPassAt == KernelSchedulerCluster.never else { return }
    let (next, overflow) = unsafe cluster.pointee.lastPassAt.addingReportingOverflow(
      policy.clusterPeriodNS)
    unsafe cluster.pointee.nextPassAt =
      overflow || next <= now ? now : min(next, KernelSchedulerCluster.never - 1)
    let carrier = unsafe cluster.pointee.carrier
    if carrier >= 0 {
      notify(carrier, from: here)
    } else {
      unsafe seekCarrier(cluster, from: here)
    }
  }

  /// Mark that frequency input evidence naming one processor's cluster has
  /// changed, and make the cluster's ordinary bounded pass observe it. The
  /// pass remains timer-carried and at most one cluster period away; callers
  /// use this for evidence already produced under the scheduler lock rather
  /// than running frequency work inside an unrelated operation.
  // Invariant: as this file's header.
  @_semantics("tarwin.context.any")
  func noteFrequencyEvidence(on cpu: Int, now: UInt64, from here: Int) {
    guard cpu >= 0, cpu < cpuCount else { return }
    let cluster = unsafe clusterRecord(of: cpu)
    guard unsafe cluster.pointee.governed else { return }
    unsafe cluster.pointee.frequencyDue = true
    unsafe armClusterPass(cluster, now: now, from: here)
  }

  /// Mark the frequency evidence of a migration that crossed a cluster
  /// boundary. A migrated thread changes both where its future utilization
  /// is charged and, when it belongs to a work interval, which cluster the
  /// interval's demand floor names. The input change belongs to the migration
  /// itself: a queued or sleeping member would otherwise leave both clusters
  /// stale until an unrelated dispatch. The ordinary pass bound remains the
  /// cluster period; this only schedules the next pass and never runs
  /// frequency work inside the migration.
  // Invariant: as this file's header; both processors are valid migration
  // endpoints accepted by the coordinator.
  @_semantics("tarwin.context.any")
  func noteMigrationFrequencyEvidence(
    from sourceCPU: Int, to destinationCPU: Int, now: UInt64, from here: Int
  ) {
    guard sourceCPU != destinationCPU,
      sourceCPU >= 0, sourceCPU < cpuCount,
      destinationCPU >= 0, destinationCPU < cpuCount
    else { return }
    let source = unsafe clusterRecord(of: sourceCPU)
    let destination = unsafe clusterRecord(of: destinationCPU)
    guard unsafe source.pointee.id != destination.pointee.id else { return }
    noteFrequencyEvidence(on: sourceCPU, now: now, from: here)
    noteFrequencyEvidence(on: destinationCPU, now: now, from: here)
  }

  /// A processor's part in its cluster's pass at the end of a scheduler
  /// operation: whether the pass must be armed, who carries it, and the
  /// time this processor's timer owes it, if this is the carrier.
  // Invariant: as this file's header; `cpu` is the caller's processor.
  @_semantics("tarwin.context.any")
  func clusterPassDeadline(_ cpu: Int, busy: Bool, switched: Bool, now: UInt64) -> UInt64? {
    let cluster = unsafe clusterRecord(of: cpu)
    if switched, unsafe cluster.pointee.governed { unsafe cluster.pointee.frequencyDue = true }
    if !busy, unsafe cluster.pointee.carrier == cpu {
      // An idle processor's timer carries nothing.
      unsafe cluster.pointee.carrier = -1
      if unsafe cluster.pointee.nextPassAt != KernelSchedulerCluster.never {
        unsafe seekCarrier(cluster, from: cpu)
      }
    }
    let load = unsafe heart(cpu).pointee.runnableLoad
    let due = unsafe cluster.pointee.frequencyDue
    if (busy && load > 1) || due { unsafe armClusterPass(cluster, now: now, from: cpu) }
    guard busy, unsafe cluster.pointee.nextPassAt != KernelSchedulerCluster.never else {
      return nil
    }
    if unsafe cluster.pointee.carrier < 0 { unsafe cluster.pointee.carrier = cpu }
    return unsafe cluster.pointee.carrier == cpu ? cluster.pointee.nextPassAt : nil
  }

  /// Run the pass of the caller's cluster when it is due.
  // Invariant: as this file's header and `setResident`; `cpu` is the
  // caller's processor.
  @_semantics("tarwin.context.any")
  func runClusterPassIfDue(_ cpu: Int, now: UInt64) {
    let cluster = unsafe clusterRecord(of: cpu)
    guard unsafe cluster.pointee.nextPassAt <= now else { return }
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.lastPassAt = now
    unsafe cluster.pointee.passes &+= 1
    let id = unsafe cluster.pointee.id

    // Re-evaluate the enforcement evidence already held before balancing:
    // a ceiling lowered since the last pass must not let one more migration
    // use stale headroom. The frequency selection below may tighten or
    // restore that evidence again in the same serialization.
    var frequencyDomain: KernelFrequencyDomain?
    if unsafe cluster.pointee.governed {
      frequencyDomain = Platform.frequencyDomain(cluster: id)
      if let domain = frequencyDomain {
        unsafe refreshThermalPressureEnforcement(
          cluster, id: id, points: domain.points, now: now, from: cpu)
        unsafe publishThermalHeadroom(
          cluster, points: domain.points, now: now,
          ceiling: effectiveThermalCeilingHz(
            cluster, points: domain.points,
            platformCeilingHz: Platform.thermalCeilingHz(cluster: id)))
      } else {
        unsafe cluster.pointee.governed = false
        unsafe cluster.pointee.frequencyDue = false
        unsafe publishThermalHeadroom(cluster, points: nil, now: now, ceiling: 0)
      }
    }

    // Section 12.8: one round of balancing within the cluster.
    let outcome = unsafe coordinator.pointee.balanceCluster(
      id, now: now, environments: environmentBuffer, ledger: &ledger.pointee,
      placement: { thread, _ in Platform.placement(of: thread) },
      energyEvaluation: { cpu, demand in wakeEnergyEvaluation(cpu: cpu, demandPpb: demand) },
      migrateMachineFrame: { thread, from, to in frameMayMove(thread, from, to) })
    if case .migrated(let thread, let from, let to, _) = outcome {
      setResident(thread, to)
      notify(from, from: cpu)
      notify(to, from: cpu)
      unsafe cluster.pointee.balanceMoves &+= 1
    }

    // Section 12.7 rule 1: the cluster's frequency.
    guard unsafe cluster.pointee.governed, let domain = frequencyDomain else { return }
    unsafe cluster.pointee.frequencyPasses &+= 1
    let ceiling = unsafe effectiveThermalCeilingHz(
      cluster, points: domain.points,
      platformCeilingHz: Platform.thermalCeilingHz(cluster: id))
    let intervals = Platform.workIntervalDemandPpb(cluster: id, at: now)
    let before = unsafe cluster.pointee.frequency.governor.utilization.ppb
    var hardware = PlatformFrequencyHardware<Platform>()
    let step = unsafe coordinator.pointee.runClusterFrequencyPass(
      cluster: id, now: now,
      utilizationSamples: UnsafeMutableBufferPointer(start: utilizationSamples, count: cpuCount),
      workIntervalPpb: intervals, points: domain.points, thermalCeilingHz: ceiling,
      boostPolicy: domain.boost, control: &cluster.pointee.frequency, hardware: &hardware)
    // A coordinated local write accepted inside the request is exact
    // frequency evidence too. Drain it before this pass can resume a thread;
    // waiting for an unrelated later pass would charge the intervening
    // execution to the old control point.
    applyFrequencyBoundaries(on: cpu)
    unsafe publishThermalHeadroom(cluster, points: domain.points, now: now, ceiling: ceiling)
    let frequencyTransitionPending = unsafe cluster.pointee.frequency.effectiveAt > now
    let atRest: Bool
    switch step.outcome {
    case .requested, .refused:
      // The hardware has just moved, or is still owed the request.
      atRest = false
    case .noPoint:
      atRest = true
    case .held:
      // The decayed utilization moves a quarter of the way to what was
      // measured at each pass. The cluster is at rest when the point it
      // holds is also the one chosen where the utilization is heading.
      let after = unsafe cluster.pointee.frequency.governor.utilization.ppb
      let limit: UInt64 =
        after >= before
        ? min(UInt64(before) + 4 * UInt64(after - before), 1_000_000_000)
        : UInt64(before) - min(4 * UInt64(before - after), UInt64(before))
      if step.selected,
        let boost = unsafe coordinator.pointee.runningFrequencyBoost(
          cluster: id, now: now, policy: domain.boost)
      {
        let heading = unsafe selectFrequency(
          domain.points,
          demandPpb: frequencyDemandPpb(
            decayedUtilizationPpb: UInt32(limit), qosBoostPpb: boost, workIntervalPpb: intervals),
          thermalCeilingHz: ceiling)
        atRest = heading == step.point && !frequencyTransitionPending
      } else {
        // The governor took no measurement; the next change asks again, but
        // an accepted transition still owes one pass at which it is in force.
        atRest = !frequencyTransitionPending
      }
    }
    unsafe cluster.pointee.frequencyDue = !atRest
    if !atRest {
      let (next, overflow) = now.addingReportingOverflow(policy.clusterPeriodNS)
      unsafe cluster.pointee.nextPassAt =
        overflow ? KernelSchedulerCluster.never - 1 : min(next, KernelSchedulerCluster.never - 1)
    }
  }

  /// Arm the ordinary cluster pass after a thermal frequency write whose
  /// evidence is not final. A refusal is still owed the request; an accepted
  /// request may become effective only after `now`, so one later pass is
  /// needed both to retry/refine the governor and to republish placement
  /// headroom from positive in-force evidence. `armClusterPass` keeps the
  /// pass on the cluster's ordinary bounded carrier rather than adding a
  /// thermal tick of its own.
  // Invariant: as this file's header; `record` is the validated compact
  // cluster record and `cpu` is the caller's processor.
  @_semantics("tarwin.context.any")
  func armThermalFrequencyFollowUp(
    _ record: UnsafeMutablePointer<KernelSchedulerCluster>,
    after step: ClusterFrequencyStep, now: UInt64, from cpu: Int
  ) {
    switch step.outcome {
    case .requested, .refused:
      unsafe record.pointee.frequencyDue = true
      unsafe armClusterPass(record, now: now, from: cpu)
    case .held, .noPoint:
      break
    }
  }

  /// Lift a pressure escalation after the frequency evidence that was missing
  /// arrives late. The measured pressure and ladder do not change: only the
  /// temporary stricter enforcement rung is reconsidered. Positive recovery
  /// evidence is an accepted operating point already in force at or below the
  /// measured rung's effective ceiling. A point slower than that ceiling is
  /// sufficient — the escalation existed only because the measured frequency
  /// step itself was uncertified, and once any certified in-force point is
  /// inside it the less disruptive frequency protection is again doing its
  /// work. The frequency pass immediately after this lift may raise the
  /// operating point inside the same ceiling.
  ///
  /// The lift is deliberately serialized before balancing: no migration in
  /// this pass sees the older, stricter class restriction as fresh placement
  /// evidence. If the throttle installation itself is invalid the enforcement
  /// state is left unchanged rather than publishing frequency recovery without
  /// its class half.
  // Invariant: as this file's header; `record` is the validated compact
  // cluster record and `points` is its current operating-point table.
  @_semantics("tarwin.context.any")
  func refreshThermalPressureEnforcement(
    _ record: UnsafeMutablePointer<KernelSchedulerCluster>, id: UInt32,
    points: UnsafeBufferPointer<FrequencyPoint>, now: UInt64, from cpu: Int
  ) {
    guard let measured = unsafe record.pointee.thermalMeasuredLevel,
      let enforcement = unsafe record.pointee.thermalEnforcementLevel,
      enforcement != measured,
      let ladder = unsafe record.pointee.thermalLadder,
      unsafe record.pointee.thermalThrottleWindowNS != 0
    else { return }
    let maximum = unsafe maximumFrequencyHz(of: points)
    guard maximum != 0,
      let reaction = clusterThermalReaction(
        level: measured, ladder: ladder, maximumFrequencyHz: maximum,
        windowNS: unsafe record.pointee.thermalThrottleWindowNS,
        measuredLevel: measured)
    else { return }
    let ceiling = min(
      Platform.thermalCeilingHz(cluster: id), reaction.frequencyCeilingHz)
    guard let point = unsafe record.pointee.frequency.requestedPoint,
      point >= 0, point < points.count,
      unsafe record.pointee.frequency.effectiveAt <= now,
      unsafe points[point].hz <= ceiling
    else { return }
    guard
      unsafe coordinator.pointee.applyThermalThrottle(
        cluster: id, policy: reaction.throttlePolicy, now: now,
        reschedule: { target in notify(target, from: cpu) }) != nil
    else { return }
    unsafe record.pointee.thermalEnforcementLevel = measured
    unsafe record.pointee.runtimeCapsActive = reaction.throttlePolicy.map {
      $0.backgroundCapPpb != nil || $0.utilityCapPpb != nil || $0.initiatedCapPpb != nil
    } ?? false
  }

  /// Install the scheduler half of one propagated thermal decision. The
  /// propagation composition has already completed the frequency half of
  /// section 26.4 for every governed cluster; this entry point must never
  /// run another frequency selection of its own. It installs exactly the
  /// decision's class caps on every CPU of the cluster, records the
  /// decision's positive or negative headroom evidence, and republishes the
  /// placement environments inside the same scheduler-lock serialization.
  /// Each member's final placement bit remains conjunctive with that
  /// processor's independent platform thermal evidence.
  ///
  /// Repeating an unchanged policy keeps every run queue's accounting
  /// window and interrupts no CPU. Nil means no such compact cluster or an
  /// invalid policy, with nothing changed. A partial throttle installation
  /// is reported exactly as in `SchedulerClusterThrottleStep`; the decision
  /// still replaces the cluster's propagated enforcement state because the
  /// queues that accepted it now enforce the newer class policy.
  // Invariant: as this file's header; the compact cluster identifier is
  // checked before the cluster record is indexed.
  @_semantics("tarwin.context.any")
  public func enforcePropagatedThermalDecision(
    cluster: UInt32, throttle: ThermalThrottlePolicy?, thermalHeadroom: Bool
  ) -> SchedulerClusterThrottleStep? {
    guard cluster < UInt32(clusterCount), throttle?.isValid ?? true else { return nil }
    let mask = enter()
    let step = enforcePropagatedThermalDecisionLocked(
      cluster: cluster, throttle: throttle, thermalHeadroom: thermalHeadroom)
    leave(mask)
    return step
  }

  /// `enforcePropagatedThermalDecision` for a thermal composition that
  /// already holds the scheduler lock while propagating one machine-wide
  /// evaluation. Using the locked form keeps frequency-first ordering and
  /// class enforcement in one serialization rather than dropping and
  /// reacquiring the scheduler between clusters.
  // Invariant: as this file's header; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  public func enforcePropagatedThermalDecisionLocked(
    cluster: UInt32, throttle: ThermalThrottlePolicy?, thermalHeadroom: Bool
  ) -> SchedulerClusterThrottleStep? {
    guard cluster < UInt32(clusterCount), throttle?.isValid ?? true else { return nil }
    let cpu = Platform.currentCPU()
    let now = monotonic()
    let record = unsafe clusters + Int(cluster)
    guard unsafe record.pointee.id == cluster else { return nil }
    guard
      let step = unsafe coordinator.pointee.applyThermalThrottle(
        cluster: cluster, policy: throttle, now: now,
        reschedule: { target in notify(target, from: cpu) })
    else { return nil }
    unsafe record.pointee.runtimeCapsActive = throttle.map {
      $0.backgroundCapPpb != nil || $0.utilityCapPpb != nil || $0.initiatedCapPpb != nil
    } ?? false
    unsafe record.pointee.propagatedThermalEnforcement = true
    unsafe record.pointee.propagatedThermalHeadroom = thermalHeadroom
    unsafe publishThermalHeadroom(record, points: nil, now: now, ceiling: 0)
    settle(cpu)
    return step
  }

  /// Apply one thermal-pressure reaction to a whole cluster. The platform
  /// must already have moved its thermal ceiling before calling this: the
  /// frequency pass below reads the lower of that ceiling and any persistent
  /// pressure-driven reaction ceiling, asks the hardware first, exactly as
  /// section 26.4 orders the protection, and installs the class runtime caps
  /// second. Both halves are inside one scheduler-lock
  /// serialization. A hardware refusal or accepted future transition arms
  /// the cluster's ordinary periodic pass for its later evidence; neither
  /// suppresses the class restrictions.
  ///
  /// Nil means no such compact cluster or an invalid policy, with nothing
  /// changed. A nil frequency step in the result means the platform does not
  /// publish operating points for the cluster; the class caps are still the
  /// enforceable half of the reaction.
  // Invariant: as this file's header; the compact cluster identifier is
  // checked before the cluster record is indexed. The reschedule closure
  // only names CPUs the coordinator's validated cluster lists supplied.
  @_semantics("tarwin.context.any")
  public func applyThermalReaction(
    cluster: UInt32, policy: ThermalThrottlePolicy?
  ) -> KernelThermalReactionStep? {
    guard cluster < UInt32(clusterCount), policy?.isValid ?? true else { return nil }
    let mask = enter()
    let cpu = Platform.currentCPU()
    let now = monotonic()
    let record = unsafe clusters + Int(cluster)
    guard unsafe record.pointee.id == cluster else {
      leave(mask)
      return nil
    }

    var frequencyStep: ClusterFrequencyStep?
    var reactionPoints: UnsafeBufferPointer<FrequencyPoint>?
    var reactionCeiling = UInt64(0)
    if let domain = Platform.frequencyDomain(cluster: cluster) {
      unsafe record.pointee.governed = true
      let ceiling = unsafe effectiveThermalCeilingHz(
        record, points: domain.points,
        platformCeilingHz: Platform.thermalCeilingHz(cluster: cluster))
      unsafe reactionPoints = unsafe domain.points
      reactionCeiling = ceiling
      let intervals = Platform.workIntervalDemandPpb(cluster: cluster, at: now)
      var hardware = PlatformFrequencyHardware<Platform>()
      let step = unsafe coordinator.pointee.runClusterFrequencyPass(
        cluster: cluster, now: now,
        utilizationSamples: UnsafeMutableBufferPointer(start: utilizationSamples, count: cpuCount),
        workIntervalPpb: intervals, points: domain.points, thermalCeilingHz: ceiling,
        boostPolicy: domain.boost, control: &record.pointee.frequency, hardware: &hardware)
      applyFrequencyBoundaries(on: cpu)
      frequencyStep = step
      unsafe record.pointee.frequencyPasses &+= 1
      unsafe armThermalFrequencyFollowUp(record, after: step, now: now, from: cpu)
    }

    guard
      let throttleStep = unsafe coordinator.pointee.applyThermalThrottle(
        cluster: cluster, policy: policy, now: now,
        reschedule: { target in notify(target, from: cpu) })
    else {
      leave(mask)
      return nil
    }
    unsafe record.pointee.runtimeCapsActive = policy.map {
      $0.backgroundCapPpb != nil || $0.utilityCapPpb != nil || $0.initiatedCapPpb != nil
    } ?? false
    unsafe record.pointee.propagatedThermalEnforcement = false
    unsafe record.pointee.propagatedThermalHeadroom = false
    unsafe publishThermalHeadroom(
      record, points: reactionPoints, now: now, ceiling: reactionCeiling)
    settle(cpu)
    leave(mask)
    return KernelThermalReactionStep(frequency: frequencyStep, throttle: throttleStep)
  }

  /// Apply the thermal response ladder of one pressure report to a whole
  /// cluster. This is the kernel composition of section 26.4's ordered
  /// protection: frequency is asked first; when there is no positive evidence
  /// that a point inside the rung's ceiling is already in force, enforcement
  /// moves immediately to the next rung, asks again at its lower ceiling, and
  /// only then installs that final rung's class runtime caps. Fair, Serious
  /// and Critical are at most one bounded frequency pass each; Nominal and
  /// Critical never escalate further. The measured level remains the report
  /// itself, so recovery is evaluated from the machine's newer pressure, not
  /// from the temporary enforcement level.
  ///
  /// The platform's independent ceiling remains absolute: each pass uses the
  /// lower of the ladder ceiling and `Platform.thermalCeilingHz`, and
  /// enforcement evidence is judged against that same effective ceiling. A
  /// lower platform ceiling can therefore satisfy the ladder, but a point
  /// above the effective ceiling is never positive evidence merely because it
  /// remains below the ladder's own fraction.
  ///
  /// Nil means no such compact cluster, no validated operating-point table,
  /// or an invalid throttle installation, with no runtime-cap change. This
  /// entry point is intentionally frequency-domain specific: a composition
  /// with no operating points can still use `applyThermalReaction` when its
  /// only enforceable half is class restriction.
  // Invariant: as this file's header; the compact cluster identifier is
  // checked before the cluster record is indexed. Every bounded pass uses
  // the scheduler's validated cluster chain and sample storage, and the
  // escalation loop is bounded by the four ladder rungs.
  @_semantics("tarwin.context.any")
  public func applyThermalPressure(
    cluster: UInt32, pressure: ThermalPressureLevel, ladder: ThermalResponseLadder,
    throttleWindowNS: UInt64
  ) -> KernelThermalPressureStep? {
    guard cluster < UInt32(clusterCount), throttleWindowNS != 0 else { return nil }
    let mask = enter()
    let step = applyThermalPressureLocked(
      cluster: cluster, pressure: pressure, ladder: ladder, throttleWindowNS: throttleWindowNS)
    leave(mask)
    return step
  }

  /// `applyThermalPressure` for a composition that already holds the
  /// scheduler lock, exactly as `settleEnergyLocked` is the locked form of
  /// `settleEnergy`. A zone or power composition that must serialize the
  /// evaluation behind the report with the reaction itself — so a cooling
  /// report can never be applied behind the heating report it supersedes —
  /// enters the scheduler once and applies every governed cluster through
  /// this form inside that one serialization.
  // Invariant: as this file's header; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  public func applyThermalPressureLocked(
    cluster: UInt32, pressure: ThermalPressureLevel, ladder: ThermalResponseLadder,
    throttleWindowNS: UInt64
  ) -> KernelThermalPressureStep? {
    guard cluster < UInt32(clusterCount), throttleWindowNS != 0 else { return nil }
    let cpu = Platform.currentCPU()
    let now = monotonic()
    let record = unsafe clusters + Int(cluster)
    guard unsafe record.pointee.id == cluster,
      let domain = Platform.frequencyDomain(cluster: cluster)
    else {
      return nil
    }

    // The ladder fraction is of the strongest frequency the table offers,
    // not of the first or last storage position. Scanning the cluster-local
    // table keeps malformed ordering from silently inverting the ceiling.
    var usablePoints = false
    let pointCount = unsafe domain.points.count
    for index in 0..<pointCount {
      let point = unsafe domain.points[index]
      if point.hz != 0, point.capacity != 0 { usablePoints = true }
    }
    let maximumFrequencyHz = unsafe maximumFrequencyHz(of: domain.points)
    guard usablePoints, maximumFrequencyHz != 0 else {
      return nil
    }

    unsafe record.pointee.governed = true
    var enforcement = pressure
    var finalReaction: ClusterThermalReaction?
    var finalStep: ClusterFrequencyStep?
    var finalCeiling = UInt64(0)
    let intervals = Platform.workIntervalDemandPpb(cluster: cluster, at: now)

    while true {
      guard let reaction = clusterThermalReaction(
        level: enforcement, ladder: ladder, maximumFrequencyHz: maximumFrequencyHz,
        windowNS: throttleWindowNS, measuredLevel: pressure)
      else {
        return nil
      }
      let platformCeiling = Platform.thermalCeilingHz(cluster: cluster)
      // During this replacing reaction the rung being evaluated is the
      // pressure ceiling; persistent state still names the previous rung
      // and is intentionally not consulted here.
      let effectiveCeiling = min(reaction.frequencyCeilingHz, platformCeiling)
      var hardware = PlatformFrequencyHardware<Platform>()
      let step = unsafe coordinator.pointee.runClusterFrequencyPass(
        cluster: cluster, now: now,
        utilizationSamples: UnsafeMutableBufferPointer(start: utilizationSamples, count: cpuCount),
        workIntervalPpb: intervals, points: domain.points, thermalCeilingHz: effectiveCeiling,
        boostPolicy: domain.boost, control: &record.pointee.frequency, hardware: &hardware)
      // As in the periodic pass, drain write-observing boundary evidence
      // before a thread can resume under this reaction.
      applyFrequencyBoundaries(on: cpu)
      unsafe record.pointee.frequencyPasses &+= 1

      var enforced = false
      if let point = unsafe record.pointee.frequency.requestedPoint,
        point >= 0, point < pointCount,
        unsafe record.pointee.frequency.effectiveAt <= now
      {
        enforced = unsafe domain.points[point].hz <= effectiveCeiling
      }
      finalReaction = reaction.withFrequencyEnforcement(enforced)
      finalStep = step
      finalCeiling = effectiveCeiling

      if enforced || enforcement == .nominal || enforcement == .critical { break }
      let next = thermalNextEnforcementPressure(after: enforcement)
      guard next != enforcement else { break }
      enforcement = next
    }

    guard let reaction = finalReaction, let frequencyStep = finalStep else {
      return nil
    }
    unsafe armThermalFrequencyFollowUp(record, after: frequencyStep, now: now, from: cpu)
    unsafe record.pointee.thermalMeasuredLevel = pressure
    unsafe record.pointee.thermalEnforcementLevel = reaction.level
    unsafe record.pointee.thermalLadder = ladder
    unsafe record.pointee.thermalThrottleWindowNS = throttleWindowNS

    guard
      let throttleStep = unsafe coordinator.pointee.applyThermalThrottle(
        cluster: cluster, policy: reaction.throttlePolicy, now: now,
        reschedule: { target in notify(target, from: cpu) })
    else {
      return nil
    }
    unsafe record.pointee.runtimeCapsActive = reaction.throttlePolicy.map {
      $0.backgroundCapPpb != nil || $0.utilityCapPpb != nil || $0.initiatedCapPpb != nil
    } ?? false
    unsafe record.pointee.propagatedThermalEnforcement = false
    unsafe record.pointee.propagatedThermalHeadroom = false
    // The reaction value returned to the caller reports enforcement of the
    // ladder ceiling. Placement headroom is stricter: it is positive only
    // when the whole operating range is available and no runtime cap is
    // active, which `publishThermalHeadroom` evaluates independently.
    unsafe publishThermalHeadroom(
      record, points: domain.points, now: now, ceiling: finalCeiling)
    settle(cpu)
    return KernelThermalPressureStep(
      reaction: reaction, effectiveFrequencyCeilingHz: finalCeiling,
      frequency: frequencyStep, throttle: throttleStep)
  }

  /// Mark one cluster's frequency inputs changed and arm the pass that
  /// chooses from them. The caller holds the scheduler lock, except at the
  /// strictly pre-publication boot point documented on
  /// `activateFrequencyAtBoot`.
  // Invariant: as this file's header; `cluster` is the record of a valid
  // processor's cluster.
  @_semantics("tarwin.context.any")
  private func markFrequencyForReview(
    _ cluster: UnsafeMutablePointer<KernelSchedulerCluster>, now: UInt64,
    domain: KernelFrequencyDomain?, from here: Int
  ) {
    unsafe cluster.pointee.governed = true
    unsafe cluster.pointee.frequencyDue = true
    let id = unsafe cluster.pointee.id
    if let domain {
      unsafe publishThermalHeadroom(
        cluster, points: domain.points, now: now,
        ceiling: effectiveThermalCeilingHz(
          cluster, points: domain.points,
          platformCeilingHz: Platform.thermalCeilingHz(cluster: id)))
    } else {
      unsafe publishThermalHeadroom(cluster, points: nil, now: now, ceiling: 0)
    }
    unsafe armClusterPass(cluster, now: now, from: here)
  }

  /// Activate frequency governance for every cluster whose fixed platform
  /// table is already present, while the freshly composed scheduler is still
  /// boot-private. Fixed-machine compositions know their operating points
  /// before the first processor enters the scheduler; unlike a removable
  /// target driver they receive no later driver-arrival event, so without
  /// this boot activation their frequency passes would never be armed. The
  /// value must not have been published to any CPU yet: this is why the
  /// operation can write the same fields `reviewFrequency` writes without
  /// entering the scheduler lock or settling a processor. `now` is the boot
  /// composition's Monotonic instant, and the arming operation names no
  /// processor because none runs the scheduler yet. A cluster with no
  /// operating-point table is left dormant rather than paying a timer pass
  /// only to rediscover that empty table; if its driver arrives later, the
  /// ordinary `reviewFrequency` event remains its activation.
  // Invariant: as this file's header. The caller owns the unique scheduler
  // value and has not shared it or started any processor into it. The scan
  // is bounded by the composed cluster count, never by the machine's
  // architectural processor limit.
  @_semantics("tarwin.context.any")
  public func activateFrequencyAtBoot(now: UInt64) {
    for index in 0..<clusterCount {
      let cluster = unsafe clusters.advanced(by: index)
      let id = unsafe cluster.pointee.id
      guard let domain = Platform.frequencyDomain(cluster: id) else { continue }
      let pointCount = unsafe domain.points.count
      guard pointCount != 0 else { continue }
      unsafe markFrequencyForReview(cluster, now: now, domain: domain, from: -1)
    }
  }

  /// The platform says that what the frequency of a processor's cluster
  /// depends on changed outside the scheduler: its operating points came
  /// or went with their driver, thermal policy moved its ceiling (section
  /// 26.4), or owner policy changed a work-interval input the scheduler's
  /// interval hooks do not already observe (section 12.4). Membership,
  /// window, history and departure changes made through those hooks arm the
  /// affected clusters themselves. The cluster's next pass, at most one
  /// period after its last, chooses again. False for a processor the
  /// scheduler does not have.
  // Invariant: as this file's header; `cpu` is checked.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func reviewFrequency(clusterOf cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let mask = enter()
    let here = Platform.currentCPU()
    let now = monotonic()
    let cluster = unsafe clusterRecord(of: cpu)
    let id = unsafe cluster.pointee.id
    let domain = Platform.frequencyDomain(cluster: id)
    unsafe markFrequencyForReview(cluster, now: now, domain: domain, from: here)
    settle(here)
    leave(mask)
    return true
  }
}
