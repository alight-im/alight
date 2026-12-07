import KCore
import TarwinSched
import TarwinTime

// The periodic work of a cluster (Tarwin.md sections 12.7 rule 1 and 12.8):
// one round of balancing among its processors and one frequency pass, at
// most once in `policy.clusterPeriodNS`.
//
// There is no tick behind it (sections 12.7 rule 2 and 17.2 rule 3). A pass
// is armed only while it has something to do: a processor of the cluster
// has a thread waiting behind the one it runs, or something a frequency
// depends on changed (a processor of the cluster switched threads, or the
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

extension KernelScheduler {
  // Invariant: The storage and the indices are as this file's header
  // states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  func clusterRecord(of cpu: Int) -> UnsafeMutablePointer<KernelSchedulerCluster> {
    unsafe clusters + processor(cpu).pointee.cluster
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
    if let points = unsafe points {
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
        unsafe publishThermalHeadroom(
          cluster, points: domain.points, now: now,
          ceiling: Platform.thermalCeilingHz(cluster: id))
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
      energyEvaluation: { cpu, demand in Platform.wakeEnergyEvaluation(cpu: cpu, demandPpb: demand) },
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
    let ceiling = Platform.thermalCeilingHz(cluster: id)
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
        atRest = heading == step.point
      } else {
        // The governor took no measurement; the next change asks again.
        atRest = true
      }
    }
    unsafe cluster.pointee.frequencyDue = !atRest
    if !atRest {
      let (next, overflow) = now.addingReportingOverflow(policy.clusterPeriodNS)
      unsafe cluster.pointee.nextPassAt =
        overflow ? KernelSchedulerCluster.never - 1 : min(next, KernelSchedulerCluster.never - 1)
    }
  }

  /// Apply one thermal-pressure reaction to a whole cluster. The platform
  /// must already have moved its thermal ceiling before calling this: the
  /// frequency pass below reads that ceiling and asks the hardware first,
  /// exactly as section 26.4 orders the protection, and the class runtime
  /// caps are installed second. Both halves are inside one scheduler-lock
  /// serialization. A hardware refusal arms the cluster's ordinary periodic
  /// pass for another attempt; it never suppresses the class restrictions.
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
      let ceiling = Platform.thermalCeilingHz(cluster: cluster)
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
      if step.outcome == .refused {
        unsafe record.pointee.frequencyDue = true
        unsafe armClusterPass(record, now: now, from: cpu)
      }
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
    unsafe publishThermalHeadroom(
      record, points: reactionPoints, now: now, ceiling: reactionCeiling)
    settle(cpu)
    leave(mask)
    return KernelThermalReactionStep(frequency: frequencyStep, throttle: throttleStep)
  }

  /// The platform says that what the frequency of a processor's cluster
  /// depends on changed outside the scheduler: its operating points came
  /// or went with their driver, thermal policy moved its ceiling (section
  /// 26.4), or a work interval's demand changed (section 12.4). The
  /// cluster's next pass, at most one period after its last, chooses again.
  /// False for a processor the scheduler does not have.
  // Invariant: as this file's header; `cpu` is checked.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func reviewFrequency(clusterOf cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let mask = enter()
    let here = Platform.currentCPU()
    let cluster = unsafe clusterRecord(of: cpu)
    unsafe cluster.pointee.governed = true
    unsafe cluster.pointee.frequencyDue = true
    let now = monotonic()
    let id = unsafe cluster.pointee.id
    if let domain = Platform.frequencyDomain(cluster: id) {
      unsafe publishThermalHeadroom(
        cluster, points: domain.points, now: now,
        ceiling: Platform.thermalCeilingHz(cluster: id))
    } else {
      unsafe publishThermalHeadroom(cluster, points: nil, now: now, ceiling: 0)
    }
    unsafe armClusterPass(cluster, now: now, from: here)
    settle(here)
    leave(mask)
    return true
  }
}
