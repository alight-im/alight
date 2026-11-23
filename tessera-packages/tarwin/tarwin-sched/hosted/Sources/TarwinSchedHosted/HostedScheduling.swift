import TarwinArchHostedMachine
import TarwinSched

// The hosted port gives its scheduler boundary the shapes of
// `SchedulerMachine` without importing the scheduler; the conformance lives
// here, with the package that owns the protocol's composition.
extension HostedSchedulerMachine: @retroactive SchedulerMachine {}

/// The hosted machine's clusters as the scheduler's frequency hardware. The
/// hosted counter counts nanoseconds from the same origin as the times the
/// scheduler is driven with, so a request's completion time is already a
/// scheduler time.
public struct HostedFrequencyHardware: SchedulerFrequencyHardware, Sendable {
  public let machine: HostedMachine

  public init(machine: HostedMachine) { self.machine = machine }

  public mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    guard let index = Int(exactly: cluster),
      case .accepted(let effectiveAt) = machine.requestFrequency(cluster: index, hz: hz)
    else { return nil }
    return effectiveAt
  }
}

extension HostedMachine {
  /// A cluster's operating points as the governor's table, in the
  /// machine's order (ascending frequency), so a point's index is the same
  /// in both. `energy` is the point's power in microwatts: the governor
  /// compares it only among points of one cluster. Nil for no such cluster.
  public func schedulerFrequencyPoints(cluster: Int) -> [FrequencyPoint]? {
    operatingPoints(cluster: cluster)?.map {
      FrequencyPoint(hz: $0.hz, capacity: $0.capacity, energy: $0.powerMicrowatts)
    }
  }

  /// The same table with capacity as the governor's demand is measured: in
  /// parts per billion of the cluster's fastest point, rounded down, and at
  /// least one for a point that has any.
  public func schedulerNormalizedFrequencyPoints(cluster: Int) -> [FrequencyPoint]? {
    guard let points = operatingPoints(cluster: cluster),
      let full = points.map(\.capacity).max(), full != 0
    else { return nil }
    return points.map {
      let ppb = UInt64($0.capacity) * 1_000_000_000 / UInt64(full)
      return FrequencyPoint(hz: $0.hz, capacity: UInt32(max(ppb, 1)), energy: $0.powerMicrowatts)
    }
  }

  /// A CPU's idle states as the idle governor's table, in the machine's
  /// order, so the index the governor selects is the index the machine
  /// enters. The machine describes latencies and residency; what a state
  /// draws comes from the firmware's power description, passed as `power`
  /// with one value per state. Nil for no such CPU or a count that differs.
  public func schedulerIdleStates(cpu: Int, power: [UInt32]) -> [IdleState]? {
    let count = idleStateCount(cpu: cpu)
    guard cpu >= 0, cpu < cpuCount, count == power.count else { return nil }
    var states: [IdleState] = []
    states.reserveCapacity(count)
    for index in 0..<count {
      guard let state = idleState(cpu: cpu, index: index) else { return nil }
      states.append(IdleState(
        power: power[index], entryLatency: state.entryLatency,
        exitLatency: state.wakeLatency - state.entryLatency,
        targetResidency: state.minResidency))
    }
    return states
  }
}
