import TarwinSched

/// Mutable coordination state of one frequency cluster. It is stored in
/// caller-pinned memory and serialized by the same scheduler composition lock
/// as the run queues and frequency hardware it joins.
public struct EnergyClusterState: Equatable, Sendable {
  public var frequencyControl = ClusterFrequencyControl()
  /// Governor history for the capacity-weighted frequency pass. It is
  /// separate from tarwin-sched's unweighted governor because a composition
  /// must use exactly one utilization definition for a cluster; heterogeneous
  /// frequency domains use this one.
  public var capacityWeightedGovernor = ClusterFrequencyGovernor()
  public private(set) var reaction: ClusterThermalReaction

  @_semantics("tarwin.context.any")
  public init() {
    reaction = ClusterThermalReaction(
      level: .nominal, measuredLevel: .nominal, frequencyCeilingPpb: 1_000_000_000,
      frequencyCeilingHz: UInt64.max, throttlePolicy: nil, frequencyEnforced: false)
  }

  @_semantics("tarwin.context.any")
  mutating func apply(_ reaction: ClusterThermalReaction) {
    self.reaction = reaction
  }
}

/// The result of reacting to one thermal-pressure report. Frequency hardware
/// is always asked first; the runtime caps are then installed on the cluster's
/// run queues. A hardware refusal does not suppress the class restrictions:
/// section 26.4's ordering is a monotonic protection order, not a transaction
/// dependent on firmware accepting a frequency request.
public struct ThermalPressureOutcome: Equatable, Sendable {
  public let reaction: ClusterThermalReaction
  public let frequencyStep: ClusterFrequencyStep
  public let throttleStep: SchedulerClusterThrottleStep?

  @_semantics("tarwin.context.any")
  public init(
    reaction: ClusterThermalReaction, frequencyStep: ClusterFrequencyStep,
    throttleStep: SchedulerClusterThrottleStep?
  ) {
    self.reaction = reaction
    self.frequencyStep = frequencyStep
    self.throttleStep = throttleStep
  }
}

/// What re-examining a persistent thermal enforcement escalation found.
/// Frequency evidence is positive only when an accepted coordinated point is
/// already in force at or below the measured rung's ceiling. Until then the
/// stricter temporary enforcement must remain exactly as it was.
public enum ThermalEnforcementRefresh: Equatable, Sendable {
  /// The current reaction is not an enforcement escalation.
  case unescalated(ClusterThermalReaction)
  /// The reaction is escalated but no certified in-force frequency inside
  /// the measured ceiling exists yet.
  case awaitingFrequencyEvidence(ClusterThermalReaction)
  /// Late positive frequency evidence arrived; the measured rung's runtime
  /// caps were installed and the reaction now names that rung again.
  case lifted(reaction: ClusterThermalReaction, throttle: SchedulerClusterThrottleStep)
}

/// The scheduling half of Tarwin's power/thermal policy. This coordinator
/// joins three pieces that tarwin-sched correctly keeps independent: the
/// coordinated performance-state table of each frequency cluster, the
/// cluster's frequency governor and hardware control, and the thermal runtime
/// caps of every run queue in the cluster.
///
/// It owns no memory and no sensor. The power/thermal composer reports a
/// pressure level derived from firmware zones or sensor drivers; this object
/// validates and applies the scheduling consequences in section 26.4's order.
/// The same object answers placement headroom, so the Utility-to-performance
/// core rule of section 12.6 reacts to the identical pressure report rather
/// than to a second copy of thermal state.
@safe
public struct SchedulerEnergyCoordinator: ~Copyable, @unchecked Sendable {
  private let states: UnsafeMutableBufferPointer<EnergyClusterState>
  private let domains: UnsafeBufferPointer<ClusterFrequencyDomain>
  private let points: UnsafeBufferPointer<FrequencyPoint>
  private let ladder: ThermalResponseLadder
  private let throttleWindowNS: UInt64

  /// Compose over caller-pinned state, domain and point storage. `states` is
  /// initialized to unconstrained nominal pressure on success. Domains must
  /// be in compact cluster order and point exactly into `points`, as
  /// `buildPerformanceStateCoordination` writes them.
  // Invariant: The caller passes buffers valid for their counts and keeps
  // them pinned and serialized under the scheduler composition lock for the
  // coordinator's lifetime. Validation reads each domain and point only at
  // indexes first checked against its buffer's count.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    states: UnsafeMutableBufferPointer<EnergyClusterState>,
    domains: UnsafeBufferPointer<ClusterFrequencyDomain>,
    points: UnsafeBufferPointer<FrequencyPoint>,
    ladder: ThermalResponseLadder,
    throttleWindowNS: UInt64
  ) {
    guard !states.isEmpty, states.count <= 4_096, states.count == domains.count,
      throttleWindowNS != 0
    else { return nil }
    for index in domains.indices {
      let domain = unsafe domains[index]
      guard domain.cluster == UInt32(index), domain.cpuCount != 0,
        domain.pointCount != 0, domain.maximumFrequencyHz != 0,
        domain.pointOffset <= UInt32(points.count),
        UInt64(domain.pointOffset) + UInt64(domain.pointCount) <= UInt64(points.count)
      else { return nil }
      let start = Int(domain.pointOffset)
      let end = start + Int(domain.pointCount)
      for point in start..<end {
        guard unsafe points[point].hz != 0, unsafe points[point].capacity != 0 else { return nil }
        if point != start {
          let previousHz = unsafe points[point - 1].hz
          let currentHz = unsafe points[point].hz
          guard previousHz < currentHz else { return nil }
        }
      }
      guard unsafe points[end - 1].hz == domain.maximumFrequencyHz else { return nil }
    }
    unsafe self.states = unsafe states
    unsafe self.domains = unsafe domains
    unsafe self.points = unsafe points
    self.ladder = ladder
    self.throttleWindowNS = throttleWindowNS
    for index in states.indices {
      var state = EnergyClusterState()
      // A validated ladder's nominal rung is exactly full frequency with no
      // runtime cap, so its ceiling is the domain maximum itself. Evidence is
      // absent until the first accepted frequency point is observed.
      state.apply(ClusterThermalReaction(
        level: .nominal, measuredLevel: .nominal,
        frequencyCeilingPpb: 1_000_000_000,
        frequencyCeilingHz: unsafe domains[index].maximumFrequencyHz,
        throttlePolicy: nil, frequencyEnforced: false))
      unsafe states[index] = state
    }
  }

  // Invariant: Reads only the count of the validated state buffer.
  @_semantics("tarwin.context.any")
  public var clusterCount: Int { unsafe states.count }

  /// The reaction currently governing `cluster`, nil for a cluster outside
  /// the coordinated machine.
  // Invariant: `cluster` is checked against the validated state count before
  // the buffer element is read.
  @_semantics("tarwin.context.any")
  public borrowing func reaction(cluster: UInt32) -> ClusterThermalReaction? {
    guard cluster < UInt32(clusterCount) else { return nil }
    return unsafe states[Int(cluster)].reaction
  }

  /// Whether placement may treat the cluster as having thermal headroom for
  /// discretionary Utility work on a performance core.
  // Invariant: as `reaction(cluster:)`.
  @_semantics("tarwin.context.any")
  public borrowing func thermalHeadroom(cluster: UInt32) -> Bool {
    reaction(cluster: cluster)?.placementHeadroom ?? false
  }

  /// Compose the dynamic half of one CPU's placement environment. Core
  /// sibling evidence remains the core topology's; this coordinator supplies
  /// only the thermal pressure half. Unknown clusters fail closed with no
  /// headroom.
  @_semantics("tarwin.context.any")
  public borrowing func placementEnvironment(
    cluster: UInt32, online: Bool, runningSiblingJob: UInt64
  ) -> SchedulerCPUEnvironment {
    SchedulerCPUEnvironment(
      online: online, thermalHeadroom: thermalHeadroom(cluster: cluster),
      runningSiblingJob: runningSiblingJob)
  }

  /// Positive evidence that the cluster is at or below `ceilingHz` at `now`.
  /// The accepted point must be one of the coordinated points, already in
  /// effect, and no faster than the ceiling. A request attempt or refusal is
  /// not evidence; neither is firmware's unknown pre-boot operating point.
  // Invariant: `requestedPoint` is checked against the slice's count before
  // the point is read. `state` is the validated pinned per-cluster slot.
  @_semantics("tarwin.context.any")
  private borrowing func frequencyEnforcementEvidence(
    state: UnsafeMutablePointer<EnergyClusterState>,
    points: UnsafeBufferPointer<FrequencyPoint>, ceilingHz: UInt64, now: UInt64
  ) -> Bool {
    guard let requested = unsafe state.pointee.frequencyControl.requestedPoint,
      requested >= 0, requested < points.count,
      unsafe state.pointee.frequencyControl.effectiveAt <= now
    else { return false }
    return unsafe points[requested].hz <= ceilingHz
  }

  /// Reconsider one persistent enforcement escalation against the frequency
  /// evidence the hardware has published since the pressure report. The
  /// measured pressure and ladder do not change: only the temporary stricter
  /// rung is reconsidered. Positive recovery evidence is an accepted
  /// coordinated point already in force at or below the measured rung's
  /// ceiling. A slower point is sufficient because the escalation existed
  /// only to compensate for missing certified frequency evidence; once any
  /// certified point is inside the measured ceiling, the frequency half of
  /// that measured protection is again doing its work. The following ordinary
  /// frequency pass may then raise the point inside the same ceiling.
  ///
  /// The lift is serialized with the class-cap replacement: no run queue is
  /// given the measured rung's looser policy before certified frequency
  /// evidence exists. If the throttle installation itself is invalid the
  /// escalation is left unchanged rather than publishing frequency recovery
  /// without its class half. A partially refused installation still updates
  /// the reaction for the same reason the initial pressure reaction does:
  /// the queues that refused retain the older stricter caps, never a looser
  /// one.
  ///
  /// Nil means no such coordinated cluster or malformed throttle evidence.
  /// `.unescalated` and `.awaitingFrequencyEvidence` mutate nothing.
  // Invariant: combines the validated state/point slicing of
  // `runFrequencyPass` with the scheduler's `applyThermalThrottle` contract.
  // The caller supplies the same composition serialization as the pressure
  // report whose escalation is being reconsidered.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func refreshThermalPressureEnforcement<Machine: SchedulerMachine & ~Copyable>(
    scheduler: borrowing SchedulerSMPCoordinator<Machine>, cluster: UInt32, now: UInt64,
    reschedule: (_ cpu: Int) -> Void
  ) -> ThermalEnforcementRefresh? {
    guard cluster < UInt32(clusterCount), let stateBase = unsafe states.baseAddress else {
      return nil
    }
    let domain = unsafe domains[Int(cluster)]
    guard let clusterPoints = unsafe coordinatedFrequencyPoints(domain, in: points) else {
      return nil
    }
    let state = unsafe stateBase.advanced(by: Int(cluster))
    let current = unsafe state.pointee.reaction
    guard current.escalated else { return .unescalated(current) }
    let measured = current.measuredLevel
    guard let measuredReaction = clusterThermalReaction(
      level: measured, ladder: ladder,
      maximumFrequencyHz: domain.maximumFrequencyHz, windowNS: throttleWindowNS,
      measuredLevel: measured)
    else { return nil }
    guard unsafe frequencyEnforcementEvidence(
      state: state, points: clusterPoints,
      ceilingHz: measuredReaction.frequencyCeilingHz, now: now)
    else { return .awaitingFrequencyEvidence(current) }
    guard
      let throttleStep = scheduler.applyThermalThrottle(
        cluster: cluster, policy: measuredReaction.throttlePolicy, now: now,
        reschedule: reschedule)
    else { return nil }
    let lifted = measuredReaction.withFrequencyEnforcement(true)
    unsafe state.pointee.apply(lifted)
    return .lifted(reaction: lifted, throttle: throttleStep)
  }

  /// Run the ordinary periodic unweighted frequency pass after reconsidering
  /// a persistent enforcement escalation. This is the complete pass a normal
  /// composition should schedule: late frequency evidence first gets its one
  /// chance to lift the temporary class restrictions, then the frequency
  /// governor runs under the resulting ceiling. When no escalation exists the
  /// refresh is constant-work and leaves both the reaction and runtime caps
  /// untouched; when evidence is still future the pass remains at the
  /// stricter ceiling exactly as the kernel scheduler's periodic pass does.
  ///
  /// `reschedule` is used only if the refresh lifts an escalation. The
  /// frequency half of the pass remains `runFrequencyPass` unchanged.
  // Invariant: combines the composition serialization of
  // `refreshThermalPressureEnforcement` and `runFrequencyPass`; both validate
  // the same pinned state and point slices before use.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func runFrequencyPassAfterThermalRefresh<Machine: SchedulerMachine & ~Copyable, Hardware: SchedulerFrequencyHardware>(
    scheduler: borrowing SchedulerSMPCoordinator<Machine>, cluster: UInt32, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    workIntervalPpb: UInt32, boostPolicy: FrequencyBoostPolicy,
    hardware: inout Hardware,
    reschedule: (_ cpu: Int) -> Void
  ) -> ClusterFrequencyStep? {
    _ = refreshThermalPressureEnforcement(
      scheduler: scheduler, cluster: cluster, now: now, reschedule: reschedule)
    return unsafe runFrequencyPass(
      scheduler: scheduler, cluster: cluster, now: now,
      utilizationSamples: utilizationSamples, workIntervalPpb: workIntervalPpb,
      boostPolicy: boostPolicy, hardware: &hardware)
  }

  /// Run the ordinary periodic capacity-weighted frequency pass after
  /// reconsidering a persistent enforcement escalation. Heterogeneous
  /// domains must use this complete pass rather than first calling the
  /// unweighted frequency pass: the refresh and the frequency selection share
  /// the same cluster serialization, while utilization windows are consumed
  /// only by the exact capacity-weighted measurement.
  // Invariant: combines the composition serialization of
  // `refreshThermalPressureEnforcement` and
  // `runCapacityWeightedFrequencyPass`; every buffer remains pinned and
  // serialized by the caller.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func runCapacityWeightedFrequencyPassAfterThermalRefresh<Machine: SchedulerMachine & ~Copyable, Hardware: SchedulerFrequencyHardware>(
    scheduler: borrowing SchedulerSMPCoordinator<Machine>,
    cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>, cluster: UInt32, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    clusterHeads: UnsafeBufferPointer<UInt16>, nextCPU: UnsafeBufferPointer<UInt16>,
    workIntervalPpb: UInt32, boostPolicy: FrequencyBoostPolicy,
    hardware: inout Hardware,
    reschedule: (_ cpu: Int) -> Void
  ) -> ClusterFrequencyStep? {
    _ = refreshThermalPressureEnforcement(
      scheduler: scheduler, cluster: cluster, now: now, reschedule: reschedule)
    return unsafe runCapacityWeightedFrequencyPass(
      scheduler: scheduler, cpus: cpus, cluster: cluster, now: now,
      utilizationSamples: utilizationSamples, clusterHeads: clusterHeads,
      nextCPU: nextCPU, workIntervalPpb: workIntervalPpb, boostPolicy: boostPolicy,
      hardware: &hardware)
  }

  /// Run one frequency pass under the cluster's current thermal ceiling.
  /// Utilization measurement, QoS boost and work-interval demand remain
  /// tarwin-sched's; this composition supplies the validated coordinated
  /// operating-point slice and the per-cluster control state. The pass then
  /// republishes frequency-enforcement evidence atomically with the reaction
  /// under the same composition lock, so placement headroom is never derived
  /// from a merely attempted frequency request. This lower-level entry point
  /// deliberately does not reconsider an existing escalation; an ordinary
  /// periodic composition uses `runFrequencyPassAfterThermalRefresh` so late
  /// evidence can lift the temporary class restrictions before selection.
  // Invariant: The state buffer was validated at initialization. Its base
  // address is advanced only by a cluster index below its count, and the
  // domain's point range was checked against `points` before either buffer
  // is passed on. The caller keeps all three pinned and serialized.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func runFrequencyPass<Machine: SchedulerMachine & ~Copyable, Hardware: SchedulerFrequencyHardware>(
    scheduler: borrowing SchedulerSMPCoordinator<Machine>, cluster: UInt32, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    workIntervalPpb: UInt32, boostPolicy: FrequencyBoostPolicy,
    hardware: inout Hardware
  ) -> ClusterFrequencyStep? {
    guard cluster < UInt32(clusterCount), let stateBase = unsafe states.baseAddress else {
      return nil
    }
    let domain = unsafe domains[Int(cluster)]
    guard let clusterPoints = unsafe coordinatedFrequencyPoints(domain, in: points) else {
      return nil
    }
    let state = unsafe stateBase.advanced(by: Int(cluster))
    let ceiling = unsafe state.pointee.reaction.frequencyCeilingHz
    let step = unsafe scheduler.runClusterFrequencyPass(
      cluster: cluster, now: now, utilizationSamples: utilizationSamples,
      workIntervalPpb: workIntervalPpb, points: clusterPoints,
      thermalCeilingHz: ceiling,
      boostPolicy: boostPolicy, control: &state.pointee.frequencyControl,
      hardware: &hardware)
    let enforced = unsafe frequencyEnforcementEvidence(
      state: state, points: clusterPoints, ceilingHz: ceiling, now: now)
    let reaction = unsafe state.pointee.reaction.withFrequencyEnforcement(enforced)
    unsafe state.pointee.apply(reaction)
    return step
  }

  /// Run one frequency pass using exact capacity-weighted utilization. This
  /// is the section 12.7 pass for a frequency domain whose member CPUs have
  /// different machine-reference capacities: a busy small CPU demands only
  /// its share of the cluster's invariant work capacity, while a busy big CPU
  /// demands its larger share. The membership chains are those left by a
  /// successful performance-state coordination build, so the pass costs in
  /// proportion to this cluster's CPUs, never to unrelated CPUs in the
  /// machine.
  ///
  /// Utilization history lives in `capacityWeightedGovernor`, not in the
  /// unweighted governor embedded in `frequencyControl`. A composition must
  /// choose one of the two frequency-pass kinds for a cluster and use it
  /// consistently; both share the same hardware control and thermal ceiling,
  /// and this pass republishes enforcement evidence exactly as the other
  /// does. As with the unweighted lower-level pass, escalation recovery is
  /// deliberately separate here; use
  /// `runCapacityWeightedFrequencyPassAfterThermalRefresh` for the ordinary
  /// periodic pass of a heterogeneous domain.
  // Invariant: Combines the validated state/point slicing of
  // `runFrequencyPass` with the chain and sample invariants of
  // `measureCapacityWeightedClusterUtilizationPpb`. The caller keeps every
  // buffer pinned and serialized under the scheduler composition lock.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func runCapacityWeightedFrequencyPass<Machine: SchedulerMachine & ~Copyable, Hardware: SchedulerFrequencyHardware>(
    scheduler: borrowing SchedulerSMPCoordinator<Machine>,
    cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>, cluster: UInt32, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    clusterHeads: UnsafeBufferPointer<UInt16>, nextCPU: UnsafeBufferPointer<UInt16>,
    workIntervalPpb: UInt32, boostPolicy: FrequencyBoostPolicy,
    hardware: inout Hardware
  ) -> ClusterFrequencyStep? {
    guard cluster < UInt32(clusterCount), let stateBase = unsafe states.baseAddress else {
      return nil
    }
    let domain = unsafe domains[Int(cluster)]
    guard let clusterPoints = unsafe coordinatedFrequencyPoints(domain, in: points) else {
      return nil
    }
    let state = unsafe stateBase.advanced(by: Int(cluster))
    let ceiling = unsafe state.pointee.reaction.frequencyCeilingHz
    // Compute the QoS input before consuming the utilization window, matching
    // tarwin-sched's transactional ordering: an unknown running class leaves
    // the complete measurement available to the next pass. As in
    // `runClusterFrequencyPass`, a nil selection is not a failed frequency
    // pass: the control still keeps an existing request inside the ceiling
    // or lowers it to the fastest point the ceiling admits.
    var selection: Int?
    if let boost = scheduler.runningFrequencyBoost(cluster: cluster, now: now, policy: boostPolicy),
      let utilization = unsafe measureCapacityWeightedClusterUtilizationPpb(
        cpus: cpus, cluster: cluster, now: now, samples: utilizationSamples,
        clusterHeads: clusterHeads, nextCPU: nextCPU)
    {
      selection = unsafe state.pointee.capacityWeightedGovernor.updateMeasured(
        utilizationSamplePpb: utilization, qosBoostPpb: boost,
        workIntervalPpb: workIntervalPpb, points: clusterPoints, thermalCeilingHz: ceiling)
    } else {
      selection = nil
    }
    let step = unsafe state.pointee.frequencyControl.apply(
      selection: selection, cluster: cluster, now: now, points: clusterPoints,
      thermalCeilingHz: ceiling, hardware: &hardware)
    let enforced = unsafe frequencyEnforcementEvidence(
      state: state, points: clusterPoints, ceilingHz: ceiling, now: now)
    let reaction = unsafe state.pointee.reaction.withFrequencyEnforcement(enforced)
    unsafe state.pointee.apply(reaction)
    return step
  }

  /// React to one pressure report for one cluster. The new ceiling is stored
  /// before any frequency selection, the frequency hardware pass runs next,
  /// and only after the frequency step's positive evidence has been evaluated are
  /// Background/Utility/UserInitiated runtime caps installed in the cluster's
  /// run queues. When the evidence is absent, enforcement escalates one step
  /// of section 26.4's order and the frequency pass runs again at the lower
  /// ceiling; escalation is bounded by Critical and never changes the
  /// measured, process-visible pressure. The same ordering is used when
  /// pressure recovers: raising frequency while the old class caps are still
  /// enforced can never exceed the old thermal permissions, and removing the
  /// caps then restores work without a second frequency request.
  ///
  /// `workIntervalPpb` is the maximum active work-interval frequency demand
  /// the caller computed for this cluster. `reschedule` is the CPU interrupt
  /// or local-redispatch action required by tarwin-sched's cluster throttle.
  // Invariant: Combines the buffer use of `runFrequencyPass` with the
  // scheduler's `applyThermalThrottle` contract. The state mutation happens
  // only through the validated per-cluster slot. Escalation is bounded by the
  // four-value pressure enum, so the loop is constant-work.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func applyThermalPressure<Machine: SchedulerMachine & ~Copyable, Hardware: SchedulerFrequencyHardware>(
    scheduler: borrowing SchedulerSMPCoordinator<Machine>, cluster: UInt32,
    pressure: ThermalPressureLevel, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    workIntervalPpb: UInt32, boostPolicy: FrequencyBoostPolicy,
    hardware: inout Hardware,
    reschedule: (_ cpu: Int) -> Void
  ) -> ThermalPressureOutcome? {
    guard cluster < UInt32(clusterCount), let stateBase = unsafe states.baseAddress else {
      return nil
    }
    let domain = unsafe domains[Int(cluster)]
    let state = unsafe stateBase.advanced(by: Int(cluster))
    var enforcementLevel = pressure
    var finalFrequencyStep: ClusterFrequencyStep?
    while true {
      guard let reaction = clusterThermalReaction(
        level: enforcementLevel, ladder: ladder,
        maximumFrequencyHz: domain.maximumFrequencyHz, windowNS: throttleWindowNS,
        measuredLevel: pressure)
      else { return nil }
      unsafe state.pointee.apply(reaction)
      guard let step = unsafe runFrequencyPass(
        scheduler: scheduler, cluster: cluster, now: now,
        utilizationSamples: utilizationSamples, workIntervalPpb: workIntervalPpb,
        boostPolicy: boostPolicy, hardware: &hardware)
      else { return nil }
      finalFrequencyStep = step
      let enforced = unsafe state.pointee.reaction.frequencyEnforced
      if enforced || enforcementLevel == .nominal || enforcementLevel == .critical { break }
      let next = thermalNextEnforcementPressure(after: enforcementLevel)
      if next == enforcementLevel { break }
      enforcementLevel = next
    }
    guard let frequencyStep = finalFrequencyStep else { return nil }
    let finalReaction = unsafe state.pointee.reaction
    let throttleStep = scheduler.applyThermalThrottle(
      cluster: cluster, policy: finalReaction.throttlePolicy, now: now,
      reschedule: reschedule)
    return ThermalPressureOutcome(
      reaction: finalReaction, frequencyStep: frequencyStep, throttleStep: throttleStep)
  }

  /// React to one pressure report using exact capacity-weighted utilization
  /// in every frequency pass. This is the thermal entry point a composition
  /// with a heterogeneous frequency domain must use: calling the unweighted
  /// thermal reaction first would consume the same accounting windows with
  /// the wrong utilization definition. The section 26.4 ordering, positive
  /// evidence escalation and constant-work bound are exactly those of
  /// `applyThermalPressure`.
  // Invariant: Combines the state and throttle invariants of
  // `applyThermalPressure` with the chain/sample invariants of
  // `runCapacityWeightedFrequencyPass`; the caller pins all buffers under the
  // same composition serialization.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func applyCapacityWeightedThermalPressure<Machine: SchedulerMachine & ~Copyable, Hardware: SchedulerFrequencyHardware>(
    scheduler: borrowing SchedulerSMPCoordinator<Machine>,
    cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>, cluster: UInt32,
    pressure: ThermalPressureLevel, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    clusterHeads: UnsafeBufferPointer<UInt16>, nextCPU: UnsafeBufferPointer<UInt16>,
    workIntervalPpb: UInt32, boostPolicy: FrequencyBoostPolicy,
    hardware: inout Hardware,
    reschedule: (_ cpu: Int) -> Void
  ) -> ThermalPressureOutcome? {
    guard cluster < UInt32(clusterCount), let stateBase = unsafe states.baseAddress else {
      return nil
    }
    let domain = unsafe domains[Int(cluster)]
    let state = unsafe stateBase.advanced(by: Int(cluster))
    var enforcementLevel = pressure
    var finalFrequencyStep: ClusterFrequencyStep?
    while true {
      guard let reaction = clusterThermalReaction(
        level: enforcementLevel, ladder: ladder,
        maximumFrequencyHz: domain.maximumFrequencyHz, windowNS: throttleWindowNS,
        measuredLevel: pressure)
      else { return nil }
      unsafe state.pointee.apply(reaction)
      guard let step = unsafe runCapacityWeightedFrequencyPass(
        scheduler: scheduler, cpus: cpus, cluster: cluster, now: now,
        utilizationSamples: utilizationSamples,
        clusterHeads: clusterHeads, nextCPU: nextCPU,
        workIntervalPpb: workIntervalPpb, boostPolicy: boostPolicy,
        hardware: &hardware)
      else { return nil }
      finalFrequencyStep = step
      let enforced = unsafe state.pointee.reaction.frequencyEnforced
      if enforced || enforcementLevel == .nominal || enforcementLevel == .critical { break }
      let next = thermalNextEnforcementPressure(after: enforcementLevel)
      if next == enforcementLevel { break }
      enforcementLevel = next
    }
    guard let frequencyStep = finalFrequencyStep else { return nil }
    let finalReaction = unsafe state.pointee.reaction
    let throttleStep = scheduler.applyThermalThrottle(
      cluster: cluster, policy: finalReaction.throttlePolicy, now: now,
      reschedule: reschedule)
    return ThermalPressureOutcome(
      reaction: finalReaction, frequencyStep: frequencyStep, throttleStep: throttleStep)
  }
}
