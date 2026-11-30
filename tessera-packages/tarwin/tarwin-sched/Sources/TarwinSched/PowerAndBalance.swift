/// One frequency supported by a CPU cluster. Capacity and energy use the
/// platform model's units at that frequency; capacity demand is ppb of the
/// cluster's maximum capacity.
public struct FrequencyPoint {
  public let hz: UInt64
  public let capacity: UInt32
  public let energy: UInt32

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

  public init() {}

  @discardableResult
  public mutating func charge(busyNS: UInt64, elapsedNS: UInt64) -> UInt32? {
    guard elapsedNS != 0, busyNS <= elapsedNS else { return nil }
    let product = busyNS.multipliedFullWidth(by: 1_000_000_000)
    let sample = UInt32(min(
      elapsedNS.dividingFullWidth(product).quotient, 1_000_000_000))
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
public func frequencyDemandPpb(
  decayedUtilizationPpb: UInt32, qosBoostPpb: UInt32, workIntervalPpb: UInt32
) -> UInt32 {
  let sum = UInt64(decayedUtilizationPpb) + UInt64(qosBoostPpb)
  let boosted = UInt32(min(sum, 1_000_000_000))
  return max(boosted, min(workIntervalPpb, 1_000_000_000))
}

/// Pick the least-energy frequency meeting demand. If no point can meet it,
/// pick the greatest available capacity. The thermal ceiling is absolute.
public func selectFrequency(
  _ points: UnsafeBufferPointer<FrequencyPoint>, demandPpb: UInt32, thermalCeilingHz: UInt64
) -> Int? {
  var best: Int?
  for i in points.indices {
    let point = points[i]
    guard point.hz != 0, point.hz <= thermalCeilingHz, point.capacity != 0 else { continue }
    if let oldIndex = best {
      let old = points[oldIndex]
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

  public init() {}

  /// Charge one accounting window and reselect. `qosBoostPpb` is the boost
  /// of the running threads and `workIntervalPpb` the deepest active
  /// work-interval demand, both computed by their owners. Returns nil when
  /// the window is invalid or no point survives the ceiling.
  @discardableResult
  public mutating func update(
    busyNS: UInt64, elapsedNS: UInt64, qosBoostPpb: UInt32, workIntervalPpb: UInt32,
    points: UnsafeBufferPointer<FrequencyPoint>, thermalCeilingHz: UInt64
  ) -> Int? {
    guard utilization.charge(busyNS: busyNS, elapsedNS: elapsedNS) != nil else { return nil }
    let demand = frequencyDemandPpb(
      decayedUtilizationPpb: utilization.ppb, qosBoostPpb: qosBoostPpb,
      workIntervalPpb: workIntervalPpb)
    guard let pick = selectFrequency(points, demandPpb: demand, thermalCeilingHz: thermalCeilingHz)
    else { return nil }
    selectedPoint = pick
    return pick
  }
}

/// A platform idle state. Power is model-relative, latency and residency are
/// nanoseconds. The caller supplies the tightest wake latency tolerated by
/// the currently runnable QoS mix.
public struct IdleState {
  public let power: UInt32
  public let entryLatency: UInt64
  public let exitLatency: UInt64
  public let targetResidency: UInt64

  public init(power: UInt32, entryLatency: UInt64, exitLatency: UInt64, targetResidency: UInt64) {
    self.power = power
    self.entryLatency = entryLatency
    self.exitLatency = exitLatency
    self.targetResidency = targetResidency
  }
}

/// Choose the deepest idle state predicted to pay back its entry cost without
/// exceeding the tolerated exit latency. An unrepresentable latency is rejected.
public func selectIdleState(
  _ states: UnsafeBufferPointer<IdleState>, predictedIdleNS: UInt64, wakeLatencyToleranceNS: UInt64
) -> Int? {
  var best: Int?
  for i in states.indices {
    let state = states[i]
    let (_, overflow) = state.entryLatency.addingReportingOverflow(state.exitLatency)
    guard !overflow, state.exitLatency <= wakeLatencyToleranceNS,
      state.entryLatency <= predictedIdleNS, state.targetResidency <= predictedIdleNS
    else { continue }
    if let oldIndex = best {
      let old = states[oldIndex]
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

/// One CPU's balancing view. Load is model-relative but uses one ordering
/// across the system; only the caller's placement filter may make a load
/// unavailable for a particular thread.
public struct CpuRunQueue {
  public let cluster: UInt32
  public let load: UInt32
  public let online: Bool

  public init(cluster: UInt32, load: UInt32, online: Bool) {
    self.cluster = cluster
    self.load = load
    self.online = online
  }
}

/// Find the busiest online CPU in one cluster, or in the whole system when
/// `cluster` is nil. Balancing calls this first for the idle CPU's cluster
/// and then with nil; placement filtering happens before migration.
public func busiestPullCandidate(
  _ queues: UnsafeBufferPointer<CpuRunQueue>, cluster: UInt32?, excluding: Int
) -> Int? {
  var best: Int?
  for i in queues.indices {
    guard i != excluding, queues[i].online else { continue }
    if let cluster, queues[i].cluster != cluster { continue }
    if let old = best, queues[i].load <= queues[old].load { continue }
    best = i
  }
  return best
}

/// Choose a pull donor for an idle CPU in the order required by section
/// 12.8: first the busiest online CPU in the idle CPU's cluster, then the
/// busiest online CPU in the system. Migration filtering remains a separate
/// placement decision for each candidate thread.
public func pullCandidateForIdleCPU(
  _ queues: UnsafeBufferPointer<CpuRunQueue>, idleCPU: Int
) -> Int? {
  guard queues.indices.contains(idleCPU), queues[idleCPU].online else { return nil }
  let cluster = queues[idleCPU].cluster
  return busiestPullCandidate(queues, cluster: cluster, excluding: idleCPU)
    ?? busiestPullCandidate(queues, cluster: nil, excluding: idleCPU)
}

/// A concrete pull-migration candidate. `source` is only the donor CPU selected
/// by cluster-first load ordering; the balancer must still choose a quiesced,
/// migratable thread there and use the exact run-queue migration protocol.
public struct PullMigrationPlan: Equatable, Sendable {
  public let source, destination: Int
  public init(source: Int, destination: Int) {
    self.source = source
    self.destination = destination
  }
}

/// Compose section 12.8 pull balancing with section 12.6 hard placement.
/// Demand is a preference, as in wake selection, not a hard migration gate;
/// features, online state and sibling isolation are hard gates.
public func pullMigrationPlanForIdleCPU(
  _ queues: UnsafeBufferPointer<CpuRunQueue>, cpus: UnsafeBufferPointer<CpuOffer>,
  idleCPU: Int, required: UInt64, job: UInt64, qos: UInt8, haveEfficiency: Bool
) -> PullMigrationPlan? {
  guard queues.count == cpus.count, queues.indices.contains(idleCPU), job != 0,
    (SchedClass.background...SchedClass.deadline).contains(qos),
    cpuEligible(cpus[idleCPU], required, job, qos, 0, haveEfficiency),
    let source = pullCandidateForIdleCPU(queues, idleCPU: idleCPU), queues[source].load != 0
  else { return nil }
  return PullMigrationPlan(source: source, destination: idleCPU)
}

/// Choose a periodic intra-cluster migration candidate. The source is the
/// busiest nonempty online CPU in the cluster; the destination is the best
/// hard-eligible CPU under the same demand/energy ordering as wake placement.
/// No migration is useful when the source is not more loaded. The caller owns
/// the balance period and still migrates one exact quiesced thread snapshot.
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
    guard queues[i].cluster == cluster, queues[i].online, queues[i].load != 0 else { continue }
    if let old = source, queues[i].load <= queues[old].load { continue }
    source = i
  }
  guard let busy = source else { return nil }
  var destination: Int?
  for i in queues.indices {
    guard i != busy, queues[i].cluster == cluster, queues[i].online,
      cpuEligible(cpus[i], required, job, qos, 0, haveEfficiency)
    else { continue }
    if let oldIndex = destination {
      let cpu = cpus[i], old = cpus[oldIndex]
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
  guard let target = destination, queues[busy].load > queues[target].load else { return nil }
  return PullMigrationPlan(source: busy, destination: target)
}

