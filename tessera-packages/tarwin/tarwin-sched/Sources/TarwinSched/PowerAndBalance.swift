import TarwinTime

/// One frequency supported by a CPU cluster. Capacity and energy use the
/// platform model's units at that frequency; capacity demand is ppb of the
/// cluster's maximum capacity.
public struct FrequencyPoint {
  public let hz: UInt64
  public let capacity: UInt32
  public let energy: UInt32

  @_semantics("tarwin.context.any")
  public init(hz: UInt64, capacity: UInt32, energy: UInt32) {
    self.hz = hz
    self.capacity = capacity
    self.energy = energy
  }
}

/// Decayed utilization of one CPU cluster in parts per billion. Each
/// accounting window blends into the history with weight 1/4, the same
/// estimator family as work-interval history, biased upward so frequency
/// provisioning never under-estimates a rising load. A window with no
/// elapsed time or more busy time than elapsed time is rejected.
public struct ClusterUtilization: Equatable, Sendable {
  public private(set) var ppb: UInt32 = 0
  private var hasSample = false

  @_semantics("tarwin.context.any")
  public init() {}

  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func charge(busyNS: UInt64, elapsedNS: UInt64) -> UInt32? {
    guard elapsedNS != 0, busyNS <= elapsedNS else { return nil }
    let sample = UInt32(fractionPpb(
      numerator: busyNS, denominator: elapsedNS, roundingUp: false))
    return chargeSamplePpb(sample)
  }

  /// Blend a caller-measured utilization fraction into the decaying history.
  /// This entry point is used when a multi-CPU aggregate was calculated
  /// exactly in wide arithmetic; it validates only the ppb domain, never
  /// reinterpreted raw nanosecond totals.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func chargeSamplePpb(_ sample: UInt32) -> UInt32? {
    guard sample <= 1_000_000_000 else { return nil }
    guard hasSample else {
      ppb = sample
      hasSample = true
      return ppb
    }
    // EWMA with weight 1/4; bias upward in both directions so a falling
    // load decays no faster than the exact rational value.
    if sample >= ppb {
      let delta = sample - ppb
      ppb += delta / 4 + (delta % 4 != 0 ? 1 : 0)
    } else {
      ppb -= (ppb - sample) / 4
    }
    return ppb
  }
}

/// Combine the decayed cluster load, QoS boost and work-interval demand.
/// QoS raises utilization demand while a work interval supplies an independent
/// floor; all saturation is at one full cluster.
@_semantics("tarwin.context.any")
public func frequencyDemandPpb(
  decayedUtilizationPpb: UInt32, qosBoostPpb: UInt32, workIntervalPpb: UInt32
) -> UInt32 {
  let sum = UInt64(decayedUtilizationPpb) + UInt64(qosBoostPpb)
  let boosted = UInt32(min(sum, 1_000_000_000))
  return max(boosted, min(workIntervalPpb, 1_000_000_000))
}

/// Platform QoS-to-frequency boost policy. Values are additional parts per
/// billion of cluster capacity demanded while a context of that class is
/// running. Section 12.7 requires the boost but supplies no numeric table,
/// so the platform/power composer owns these values; every entry is capped
/// at one full cluster and an invalid or unknown class fails closed.
public struct FrequencyBoostPolicy: Equatable, Sendable {
  public let background: UInt32
  public let utility: UInt32
  public let normal: UInt32
  public let initiated: UInt32
  public let interactive: UInt32
  public let deadline: UInt32

  @_semantics("tarwin.context.any")
  public init?(
    background: UInt32, utility: UInt32, normal: UInt32, initiated: UInt32,
    interactive: UInt32, deadline: UInt32
  ) {
    guard background <= 1_000_000_000, utility <= 1_000_000_000,
      normal <= 1_000_000_000, initiated <= 1_000_000_000,
      interactive <= 1_000_000_000, deadline <= 1_000_000_000
    else { return nil }
    self.background = background
    self.utility = utility
    self.normal = normal
    self.initiated = initiated
    self.interactive = interactive
    self.deadline = deadline
  }

  @_semantics("tarwin.context.any")
  public func boost(for qos: UInt8) -> UInt32? {
    switch qos {
    case SchedClass.background: background
    case SchedClass.utility: utility
    case SchedClass.normal: normal
    case SchedClass.initiated: initiated
    case SchedClass.interactive: interactive
    case SchedClass.deadline: deadline
    default: nil
    }
  }
}

/// Pick the least-energy frequency meeting demand. If no point can meet it,
/// pick the greatest available capacity. The thermal ceiling is absolute.
// Invariant: The index comes from the buffer's own `indices`, or is an
// earlier such index kept as the best so far.
@_semantics("tarwin.context.any")
public func selectFrequency(
  _ points: UnsafeBufferPointer<FrequencyPoint>, demandPpb: UInt32, thermalCeilingHz: UInt64
) -> Int? {
  var best: Int?
  for i in points.indices {
    let point = unsafe points[i]
    guard point.hz != 0, point.hz <= thermalCeilingHz, point.capacity != 0 else { continue }
    if let oldIndex = best {
      let old = unsafe points[oldIndex]
      let meets = point.capacity >= demandPpb
      let oldMeets = old.capacity >= demandPpb
      if meets != oldMeets {
        if meets { best = i }
        continue
      }
      if !meets && point.capacity != old.capacity {
        if point.capacity > old.capacity { best = i }
        continue
      }
      if point.energy != old.energy {
        if point.energy < old.energy { best = i }
        continue
      }
      if meets && point.hz < old.hz { best = i }
    } else {
      best = i
    }
  }
  return best
}

/// Per-cluster frequency governor state. One accounting window's busy time
/// decays into utilization; QoS boost and work-interval demand combine per
/// section 12.7, and the thermal ceiling is reapplied to every selection.
/// Input failure changes neither the utilization history nor the last pick.
public struct ClusterFrequencyGovernor: Equatable, Sendable {
  public private(set) var utilization = ClusterUtilization()
  public private(set) var selectedPoint: Int?

  @_semantics("tarwin.context.any")
  public init() {}

  /// Charge one accounting window and reselect. `qosBoostPpb` is the boost
  /// of the running threads and `workIntervalPpb` the deepest active
  /// work-interval demand, both computed by their owners. Returns nil when
  /// the window is invalid or no point survives the ceiling.
  // Invariant: Passes the caller's `points` buffer on unchanged;
  // `selectFrequency` reads it only through its own indices.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func update(
    busyNS: UInt64, elapsedNS: UInt64, qosBoostPpb: UInt32, workIntervalPpb: UInt32,
    points: UnsafeBufferPointer<FrequencyPoint>, thermalCeilingHz: UInt64
  ) -> Int? {
    var nextUtilization = utilization
    guard nextUtilization.charge(busyNS: busyNS, elapsedNS: elapsedNS) != nil else { return nil }
    return unsafe commitIfPointSurvives(
      nextUtilization, qosBoostPpb: qosBoostPpb, workIntervalPpb: workIntervalPpb,
      points: points, thermalCeilingHz: thermalCeilingHz)
  }

  /// Update from an exactly pre-aggregated utilization sample. Multi-CPU
  /// measurement uses this path so no cluster-wide nanosecond total has to
  /// fit in UInt64 before division.
  // Invariant: Passes the caller's `points` buffer on unchanged;
  // `selectFrequency` reads it only through its own indices.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func updateMeasured(
    utilizationSamplePpb: UInt32, qosBoostPpb: UInt32, workIntervalPpb: UInt32,
    points: UnsafeBufferPointer<FrequencyPoint>, thermalCeilingHz: UInt64
  ) -> Int? {
    var nextUtilization = utilization
    guard nextUtilization.chargeSamplePpb(utilizationSamplePpb) != nil else { return nil }
    return unsafe commitIfPointSurvives(
      nextUtilization, qosBoostPpb: qosBoostPpb, workIntervalPpb: workIntervalPpb,
      points: points, thermalCeilingHz: thermalCeilingHz)
  }

  /// Selection is validated against the would-be decayed utilization before
  /// either state is committed. This keeps a ceiling or malformed table
  /// failure from erasing load history exactly as an invalid window does.
  // Invariant: Passes the caller's `points` buffer on unchanged;
  // `selectFrequency` reads it only through its own indices.
  @_semantics("tarwin.context.any")
  private mutating func commitIfPointSurvives(
    _ nextUtilization: ClusterUtilization,
    qosBoostPpb: UInt32, workIntervalPpb: UInt32,
    points: UnsafeBufferPointer<FrequencyPoint>, thermalCeilingHz: UInt64
  ) -> Int? {
    let demand = frequencyDemandPpb(
      decayedUtilizationPpb: nextUtilization.ppb, qosBoostPpb: qosBoostPpb,
      workIntervalPpb: workIntervalPpb)
    guard let pick = unsafe selectFrequency(points, demandPpb: demand, thermalCeilingHz: thermalCeilingHz)
    else { return nil }
    utilization = nextUtilization
    selectedPoint = pick
    return pick
  }
}

/// CPU-time caps imposed by thermal policy. The power composer chooses the
/// window and class caps from the platform's thermal state; the scheduler
/// owns only their enforcement. A nil cap is unrestricted. Caps apply to
/// Background, Utility and UserInitiated because section 26.4 protects
/// UserInteractive and Deadline work for as long as hardware limits allow.
/// Default shares the UserInitiated cap: section 26.4 does not name the
/// unclassified class, and leaving it uncapped at the step that caps
/// UserInitiated would invert the precedence order and let work escape the
/// cap by not classifying itself (TS-148).
public struct ThermalThrottlePolicy: Equatable, Sendable {
  public let windowNS: UInt64
  public let backgroundCapPpb: UInt32?
  public let utilityCapPpb: UInt32?
  public let initiatedCapPpb: UInt32?

  @_semantics("tarwin.context.any")
  public init(
    windowNS: UInt64, backgroundCapPpb: UInt32? = nil,
    utilityCapPpb: UInt32? = nil, initiatedCapPpb: UInt32? = nil
  ) {
    self.windowNS = windowNS
    self.backgroundCapPpb = backgroundCapPpb
    self.utilityCapPpb = utilityCapPpb
    self.initiatedCapPpb = initiatedCapPpb
  }

  @_semantics("tarwin.context.any")
  public var isValid: Bool {
    @_semantics("tarwin.context.any")
    func valid(_ cap: UInt32?) -> Bool { cap.map { $0 <= 1_000_000_000 } ?? true }
    return windowNS != 0 && valid(backgroundCapPpb) && valid(utilityCapPpb) && valid(initiatedCapPpb)
  }

  @_semantics("tarwin.context.any")
  public func capPpb(for qos: UInt8) -> UInt32? {
    switch qos {
    case SchedClass.background: backgroundCapPpb
    case SchedClass.utility: utilityCapPpb
    case SchedClass.normal, SchedClass.initiated: initiatedCapPpb
    default: nil
    }
  }
}

/// Runtime represented by a cap in one window. A cap of one full CPU needs
/// no scheduler enforcement event and is therefore indistinguishable from no
/// cap on that CPU.
@_semantics("tarwin.context.any")
func thermalRuntimeLimit(windowNS: UInt64, capPpb: UInt32) -> UInt64? {
  guard windowNS != 0, capPpb < 1_000_000_000 else { return nil }
  let product = windowNS.multipliedFullWidth(by: UInt64(capPpb))
  return divideFullWidthBySmall(
    high: product.high, low: product.low, divisor: 1_000_000_000).quotient
}

/// A platform idle state. Power is model-relative, latency and residency are
/// nanoseconds. The caller supplies the tightest wake latency tolerated by
/// the currently runnable QoS mix.
public struct IdleState: Equatable, Sendable {
  public let power: UInt32
  public let entryLatency: UInt64
  public let exitLatency: UInt64
  public let targetResidency: UInt64

  @_semantics("tarwin.context.any")
  public init(power: UInt32, entryLatency: UInt64, exitLatency: UInt64, targetResidency: UInt64) {
    self.power = power
    self.entryLatency = entryLatency
    self.exitLatency = exitLatency
    self.targetResidency = targetResidency
  }
}

/// Choose the deepest idle state predicted to pay back its entry cost without
/// exceeding the tolerated entry-plus-exit wake latency. An unrepresentable
/// latency is rejected.
// Invariant: The index comes from the buffer's own `indices`, or is an
// earlier such index kept as the best so far.
@_semantics("tarwin.context.any")
public func selectIdleState(
  _ states: UnsafeBufferPointer<IdleState>, predictedIdleNS: UInt64, wakeLatencyToleranceNS: UInt64
) -> Int? {
  var best: Int?
  for i in states.indices {
    let state = unsafe states[i]
    let (wakeLatency, overflow) = state.entryLatency.addingReportingOverflow(state.exitLatency)
    guard !overflow, wakeLatency <= wakeLatencyToleranceNS,
      state.entryLatency <= predictedIdleNS, state.targetResidency <= predictedIdleNS
    else { continue }
    if let oldIndex = best {
      let old = unsafe states[oldIndex]
      if state.power != old.power {
        if state.power < old.power { best = i }
      } else if state.exitLatency < old.exitLatency
        || (state.exitLatency == old.exitLatency && state.entryLatency < old.entryLatency) {
        best = i
      }
    } else {
      best = i
    }
  }
  return best
}

/// Wake latency tolerated by one scheduling class. The numeric policy is
/// supplied by the platform or power composer; the scheduler does not invent
/// a class-to-latency table because section 12.7 names no values.
public struct IdleLatencyPolicy: Equatable, Sendable {
  public let background: UInt64
  public let utility: UInt64
  public let normal: UInt64
  public let initiated: UInt64
  public let interactive: UInt64
  public let deadline: UInt64

  @_semantics("tarwin.context.any")
  public init(
    background: UInt64, utility: UInt64, normal: UInt64, initiated: UInt64,
    interactive: UInt64, deadline: UInt64
  ) {
    self.background = background
    self.utility = utility
    self.normal = normal
    self.initiated = initiated
    self.interactive = interactive
    self.deadline = deadline
  }

  @_semantics("tarwin.context.any")
  public func tolerance(for qos: UInt8) -> UInt64? {
    switch qos {
    case SchedClass.background: background
    case SchedClass.utility: utility
    case SchedClass.normal: normal
    case SchedClass.initiated: initiated
    case SchedClass.interactive: interactive
    case SchedClass.deadline: deadline
    default: nil
    }
  }
}

/// One idle-entry decision. `wakeAt` is the caller's next programmed wake,
/// not a periodic tick: section 12.7 makes the kernel tickless while idle.
/// A nil state means no platform state satisfies both the prediction and the
/// QoS latency bound.
public struct IdleGovernorPlan: Equatable, Sendable {
  public let state: Int?
  public let wakeAt: UInt64?
  public let predictedIdleNS: UInt64
  public let wakeLatencyToleranceNS: UInt64

  @_semantics("tarwin.context.any")
  public init(
    state: Int?, wakeAt: UInt64?, predictedIdleNS: UInt64,
    wakeLatencyToleranceNS: UInt64
  ) {
    self.state = state
    self.wakeAt = wakeAt
    self.predictedIdleNS = predictedIdleNS
    self.wakeLatencyToleranceNS = wakeLatencyToleranceNS
  }
}

/// Predict idle duration from the next programmed wake. No wake event means
/// an unbounded prediction; a past or present event predicts no idle time.
@_semantics("tarwin.context.any")
public func predictedIdleDuration(now: UInt64, nextWakeAt: UInt64?) -> UInt64 {
  guard let nextWakeAt else { return .max }
  return nextWakeAt > now ? nextWakeAt - now : 0
}

/// Compute the tightest wake latency tolerated by the CPU's resident class
/// mix. Every resident thread counts conservatively, including sleeping and
/// suspended threads. An empty CPU has no constraint; an unknown class fails
/// closed with zero tolerance.
@_semantics("tarwin.context.any")
public func idleWakeLatencyTolerance<Machine: SchedulerMachine & ~Copyable>(
  heart: inout SchedulerHeart<Machine>, policy: IdleLatencyPolicy
) -> UInt64 {
  var sawResident = false
  var sawUnknownClass = false
  var tolerance = UInt64.max
  heart.forEachResidentClass { qos in
    sawResident = true
    if let classTolerance = policy.tolerance(for: qos) {
      tolerance = min(tolerance, classTolerance)
    } else {
      sawUnknownClass = true
    }
  }
  guard sawResident else { return .max }
  return sawUnknownClass ? 0 : tolerance
}

/// Compose section 12.7.2: prediction from this CPU's completed idle
/// residencies capped by the next programmed wake, tightest QoS latency
/// tolerance from the resident mix, and platform-state selection. The caller
/// holds the CPU queue lock and applies the plan to the transition that may
/// enter idle.
// Invariant: Passes the caller's `states` buffer on unchanged;
// `selectIdleState` reads it only through its own indices.
@_semantics("tarwin.context.any")
public func idleGovernorPlan<Machine: SchedulerMachine & ~Copyable>(
  heart: inout SchedulerHeart<Machine>, now: UInt64, nextWakeAt: UInt64?,
  states: UnsafeBufferPointer<IdleState>, latencyPolicy: IdleLatencyPolicy
) -> IdleGovernorPlan {
  let prediction = heart.predictedIdleDuration(now: now, nextWakeAt: nextWakeAt)
  let tolerance = idleWakeLatencyTolerance(heart: &heart, policy: latencyPolicy)
  return unsafe IdleGovernorPlan(
    state: selectIdleState(
      states, predictedIdleNS: prediction, wakeLatencyToleranceNS: tolerance),
    wakeAt: nextWakeAt, predictedIdleNS: prediction, wakeLatencyToleranceNS: tolerance)
}

/// Compute and arm the next idle transition's state in one composition-lock
/// operation. The transition itself remains in `SchedulerHeart`, preserving
/// its accounting-save-restore ordering.
// Invariant: Passes the caller's `states` buffer on unchanged;
// `selectIdleState` reads it only through its own indices.
@discardableResult
@_semantics("tarwin.context.any")
public func prepareIdleGovernor<Machine: SchedulerMachine & ~Copyable>(
  heart: inout SchedulerHeart<Machine>, now: UInt64, nextWakeAt: UInt64?,
  states: UnsafeBufferPointer<IdleState>, latencyPolicy: IdleLatencyPolicy
) -> IdleGovernorPlan {
  let plan = unsafe idleGovernorPlan(
    heart: &heart, now: now, nextWakeAt: nextWakeAt, states: states,
    latencyPolicy: latencyPolicy)
  heart.armIdleState(plan.state)
  return plan
}

/// The architectural one-shot comparator program after composing scheduler
/// and timer wake-ups. `none` disarms it. `unavailable` fails closed: the
/// caller must disarm the comparator and must not use a deep idle or system
/// sleep state that would discard the wake source.
public enum SchedulerWakeProgramming: Equatable, Sendable {
  case none
  case atMonotonic(UInt64)
  case unavailable
}

/// Convert an absolute Boot-clock timer wake plan into the scheduler's
/// Monotonic-clock comparator domain while the system is awake. Boot and
/// Monotonic advance together outside system sleep; their offset is the
/// current time sample, never a separate estimate.
@_semantics("tarwin.context.any")
public func monotonicWakeProgramming(
  _ timerWake: TimerWakePlan, at time: SystemTime
) -> SchedulerWakeProgramming {
  switch timerWake {
  case .none: return .none
  case .unavailable: return .unavailable
  case .atBoot(let boot):
    if boot <= time.boot { return .atMonotonic(time.monotonic) }
    let delta = boot - time.boot
    guard delta <= UInt64.max - time.monotonic else { return .unavailable }
    return .atMonotonic(time.monotonic + delta)
  }
}

/// Choose the earliest of the scheduler's own next event and the timer
/// wake plan. An unrepresentable or unavailable timer dominates because
/// dropping it would lose a timer rather than merely wake early.
@_semantics("tarwin.context.any")
public func combinedWakeProgramming(
  schedulerSliceEnd: UInt64?, timerWake: TimerWakePlan, at time: SystemTime
) -> SchedulerWakeProgramming {
  switch monotonicWakeProgramming(timerWake, at: time) {
  case .unavailable: return .unavailable
  case .none:
    if let schedulerSliceEnd { return .atMonotonic(schedulerSliceEnd) }
    return .none
  case .atMonotonic(let timer):
    if let schedulerSliceEnd { return .atMonotonic(min(schedulerSliceEnd, timer)) }
    return .atMonotonic(timer)
  }
}

/// The idle-governor decision plus the exact one-shot deadline that must be
/// programmed before the CPU enters the selected idle state.
public struct IdleGovernorWakeComposition: Equatable, Sendable {
  public let governor: IdleGovernorPlan
  public let wake: SchedulerWakeProgramming

  @_semantics("tarwin.context.any")
  public init(governor: IdleGovernorPlan, wake: SchedulerWakeProgramming) {
    self.governor = governor
    self.wake = wake
  }
}

/// Compose section 12.7.2 with section 17.2.3 under the CPU queue lock: use
/// the earlier of the scheduler's tickless event and the coalesced timer
/// slack horizon for both idle-duration prediction and the architectural
/// comparator. An unavailable timer predicts zero idle time, so the governor
/// cannot choose a deep state from which that timer would be lost.
// Invariant: Passes the caller's `states` buffer on unchanged;
// `selectIdleState` reads it only through its own indices.
@discardableResult
@_semantics("tarwin.context.any")
public func prepareIdleGovernor<Machine: SchedulerMachine & ~Copyable>(
  heart: inout SchedulerHeart<Machine>, now: UInt64, timerWake: TimerWakePlan,
  time: SystemTime, states: UnsafeBufferPointer<IdleState>, latencyPolicy: IdleLatencyPolicy
) -> IdleGovernorWakeComposition {
  let wake = combinedWakeProgramming(
    schedulerSliceEnd: heart.nextSliceEnd(now: now), timerWake: timerWake, at: time)
  let governorWakeAt: UInt64?
  switch wake {
  case .none: governorWakeAt = nil
  case .atMonotonic(let deadline): governorWakeAt = deadline
  case .unavailable: governorWakeAt = now
  }
  let governor = unsafe prepareIdleGovernor(
    heart: &heart, now: now, nextWakeAt: governorWakeAt, states: states,
    latencyPolicy: latencyPolicy)
  return IdleGovernorWakeComposition(governor: governor, wake: wake)
}

/// One CPU's balancing view. Load is model-relative but uses one ordering
/// across the system; only the caller's placement filter may make a load
/// unavailable for a particular thread.
public struct CpuRunQueue {
  public let cluster: UInt32
  public let load: UInt32
  public let online: Bool

  @_semantics("tarwin.context.any")
  public init(cluster: UInt32, load: UInt32, online: Bool) {
    self.cluster = cluster
    self.load = load
    self.online = online
  }
}

/// Find the busiest nonempty online CPU in one cluster, or in the whole
/// system when `cluster` is nil. Balancing calls this first for the idle
/// CPU's cluster and then with nil; placement filtering happens before
/// migration.
// Invariant: The index comes from the buffer's own `indices`, or is an
// earlier such index kept as the best so far.
@_semantics("tarwin.context.any")
public func busiestPullCandidate(
  _ queues: UnsafeBufferPointer<CpuRunQueue>, cluster: UInt32?, excluding: Int
) -> Int? {
  var best: Int?
  for i in queues.indices {
    guard i != excluding, unsafe queues[i].online, unsafe queues[i].load != 0 else { continue }
    if let cluster, unsafe queues[i].cluster != cluster { continue }
    if let old = best, unsafe queues[i].load <= queues[old].load { continue }
    best = i
  }
  return best
}

/// Choose a pull donor for an idle CPU in the order required by section
/// 12.8: first the busiest online CPU in the idle CPU's cluster, then the
/// busiest online CPU in the system. Migration filtering remains a separate
/// placement decision for each candidate thread.
// Invariant: `idleCPU` is checked against `queues.indices` before its queue
// is read.
@_semantics("tarwin.context.any")
public func pullCandidateForIdleCPU(
  _ queues: UnsafeBufferPointer<CpuRunQueue>, idleCPU: Int
) -> Int? {
  guard queues.indices.contains(idleCPU), unsafe queues[idleCPU].online else { return nil }
  let cluster = unsafe queues[idleCPU].cluster
  return unsafe busiestPullCandidate(queues, cluster: cluster, excluding: idleCPU)
    ?? busiestPullCandidate(queues, cluster: nil, excluding: idleCPU)
}

/// A concrete pull-migration candidate. `source` is only the donor CPU selected
/// by cluster-first load ordering; the balancer must still choose a quiesced,
/// migratable thread there and use the exact run-queue migration protocol.
public struct PullMigrationPlan: Equatable, Sendable {
  public let source, destination: Int
  @_semantics("tarwin.context.any")
  public init(source: Int, destination: Int) {
    self.source = source
    self.destination = destination
  }
}

/// Compose section 12.8 pull balancing with section 12.6 hard placement.
/// Demand is a preference, as in wake selection, not a hard migration gate;
/// features, online state and sibling isolation are hard gates.
// Invariant: `queues` and `cpus` are checked to have equal counts and
// `idleCPU` to be one of their indices; `source` is an index
// `pullCandidateForIdleCPU` returned for `queues`.
@_semantics("tarwin.context.any")
public func pullMigrationPlanForIdleCPU(
  _ queues: UnsafeBufferPointer<CpuRunQueue>, cpus: UnsafeBufferPointer<CpuOffer>,
  idleCPU: Int, required: UInt64, job: UInt64, qos: UInt8, haveEfficiency: Bool
) -> PullMigrationPlan? {
  guard queues.count == cpus.count, queues.indices.contains(idleCPU), job != 0,
    (SchedClass.background...SchedClass.deadline).contains(qos),
    unsafe cpuEligible(cpus[idleCPU], required, job, qos, 0, haveEfficiency),
    let source = unsafe pullCandidateForIdleCPU(queues, idleCPU: idleCPU), unsafe queues[source].load != 0
  else { return nil }
  return PullMigrationPlan(source: source, destination: idleCPU)
}

/// Choose a periodic intra-cluster migration candidate. The source is the
/// busiest nonempty online CPU in the cluster; the destination is the best
/// hard-eligible CPU under the same demand/energy ordering as wake placement.
/// No migration is useful when the source is not more loaded. The caller owns
/// the balance period and still migrates one exact quiesced thread snapshot.
// Invariant: `queues` and `cpus` are checked to have equal counts; every
// index comes from `queues.indices` or is an earlier such index kept as the
// best so far.
@_semantics("tarwin.context.any")
public func periodicClusterMigrationPlan(
  _ queues: UnsafeBufferPointer<CpuRunQueue>, cpus: UnsafeBufferPointer<CpuOffer>,
  cluster: UInt32, required: UInt64, job: UInt64, qos: UInt8, demand: UInt32,
  haveEfficiency: Bool
) -> PullMigrationPlan? {
  guard queues.count == cpus.count, job != 0,
    (SchedClass.background...SchedClass.deadline).contains(qos)
  else { return nil }
  var source: Int?
  for i in queues.indices {
    guard unsafe queues[i].cluster == cluster, unsafe queues[i].online, unsafe queues[i].load != 0 else { continue }
    if let old = source, unsafe queues[i].load <= queues[old].load { continue }
    source = i
  }
  guard let busy = source else { return nil }
  var destination: Int?
  for i in queues.indices {
    guard i != busy, unsafe queues[i].cluster == cluster, unsafe queues[i].online,
      unsafe cpuEligible(cpus[i], required, job, qos, 0, haveEfficiency)
    else { continue }
    if let oldIndex = destination {
      let cpu = unsafe cpus[i], old = unsafe cpus[oldIndex]
      let meets = cpu.capacity >= demand
      let oldMeets = old.capacity >= demand
      if meets != oldMeets {
        if meets { destination = i }
        continue
      }
      if !meets && cpu.capacity != old.capacity {
        if cpu.capacity > old.capacity { destination = i }
        continue
      }
      if !cpuBefore(cpu, old, qos) { continue }
    }
    destination = i
  }
  guard let target = destination, unsafe queues[busy].load > queues[target].load else { return nil }
  return PullMigrationPlan(source: busy, destination: target)
}

