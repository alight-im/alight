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
