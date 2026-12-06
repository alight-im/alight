import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedEnergy

// The hosted port gives its scheduler boundary the shapes of
// `SchedulerMachine` without importing the scheduler; the conformance lives
// here, with the package that owns the protocol's composition.
extension HostedSchedulerMachine: @retroactive SchedulerMachine {}

/// The frequency table of one hosted cluster converted exactly for the
/// scheduler: domain capacity in parts per billion of the cluster's fastest
/// point, energy in microwatts per machine-reference CPU of throughput, and
/// the CPU's best static efficiency point.
struct HostedSchedulerFrequencyConversion {
  let points: [FrequencyPoint]
  let states: [CPUPerformanceState]
  let staticEnergy: CPUStaticEnergyModel
}

/// Machine-wide capacity models from the hosted clusters' maximum operating
/// capacities. The units are already invariant work capacity, so every table
/// is comparable across clusters; a partially unclustered machine is refused
/// rather than inventing a capacity for the CPUs firmware did not describe.
func hostedSchedulerCapacityModels(machine: HostedMachine) -> [CPUCapacityModel]? {
  guard machine.cpuCount > 0, machine.clusterCount > 0 else { return nil }
  var inputs: [CPUFirmwareCapacity] = []
  inputs.reserveCapacity(machine.cpuCount)
  for cpu in 0..<machine.cpuCount {
    guard let cluster = machine.cluster(ofCPU: cpu),
      let points = machine.operatingPoints(cluster: cluster),
      let maximum = points.map(\.capacity).max(),
      let input = CPUFirmwareCapacity.invariantCapacity(maximum)
    else { return nil }
    inputs.append(input)
  }
  var models = [CPUCapacityModel](repeating: CPUCapacityModel(), count: machine.cpuCount)
  let built = inputs.withUnsafeBufferPointer { input in
    models.withUnsafeMutableBufferPointer { output in
      buildCPUCapacityModels(input, into: output)
    }
  }
  return built ? models : nil
}

/// The capacity model of a hosted machine that exposes no frequency clusters.
/// Its virtual CPUs carry no performance differentiation at all, so every one
/// is exactly the machine-reference CPU. This is distinct from a partially
/// unclustered frequency machine, which `hostedSchedulerCapacityModels`
/// refuses as contradictory firmware evidence.
func hostedSchedulerHomogeneousCapacityModels(cpuCount: Int) -> [CPUCapacityModel]? {
  guard cpuCount > 0, let unit = CPUFirmwareCapacity.invariantCapacity(1) else { return nil }
  let inputs = [CPUFirmwareCapacity](repeating: unit, count: cpuCount)
  var models = [CPUCapacityModel](repeating: CPUCapacityModel(), count: cpuCount)
  let built = inputs.withUnsafeBufferPointer { input in
    models.withUnsafeMutableBufferPointer { output in
      buildCPUCapacityModels(input, into: output)
    }
  }
  return built ? models : nil
}

/// Convert one cluster's hosted operating points. Equal capacities are kept:
/// they are distinct frequencies with potentially distinct energy costs, and
/// `selectFrequency` chooses between them. Values that quantize to zero are
/// refused rather than making a slow point look free or a little CPU look
/// faster than it is.
func hostedSchedulerFrequencyConversion(
  machine: HostedMachine, cluster: Int, cpuCapacityPpb: UInt32
) -> HostedSchedulerFrequencyConversion? {
  guard cpuCapacityPpb != 0, machine.clusterCPUs(cluster) != nil,
    let hostedPoints = machine.operatingPoints(cluster: cluster),
    let maximumCapacity = hostedPoints.map(\.capacity).max(), maximumCapacity != 0
  else { return nil }

  var points: [FrequencyPoint] = []
  points.reserveCapacity(hostedPoints.count)
  var states: [CPUPerformanceState] = []
  states.reserveCapacity(hostedPoints.count)
  var best: (model: CPUStaticEnergyModel, hz: UInt64)?
  for point in hostedPoints {
    let domainCapacity = UInt64(point.capacity) * 1_000_000_000 / UInt64(maximumCapacity)
    let machineCapacity = UInt64(cpuCapacityPpb) * UInt64(point.capacity) / UInt64(maximumCapacity)
    guard domainCapacity != 0, domainCapacity <= 1_000_000_000,
      machineCapacity != 0, machineCapacity <= 1_000_000_000
    else { return nil }
    let numerator = UInt64(point.powerMicrowatts) * 1_000_000_000
    let energy = numerator / machineCapacity + (numerator % machineCapacity == 0 ? 0 : 1)
    guard energy != 0, energy <= UInt64(UInt32.max) else { return nil }

    points.append(FrequencyPoint(
      hz: point.hz, capacity: UInt32(domainCapacity), energy: UInt32(energy)))
    states.append(CPUPerformanceState(
      performance: point.capacity, frequencyHz: point.hz,
      domainCapacityPpb: UInt32(domainCapacity), machineCapacityPpb: UInt32(machineCapacity),
      energyMicrowattsPerReferenceCPU: UInt32(energy),
      powerMicrowatts: point.powerMicrowatts))
    let candidate = CPUStaticEnergyModel(
      capacityPpb: cpuCapacityPpb, efficientCapacityPpb: UInt32(machineCapacity),
      energyMicrowattsPerReferenceCPU: UInt32(energy))
    if let old = best {
      let model = old.model
      if candidate.energyMicrowattsPerReferenceCPU < model.energyMicrowattsPerReferenceCPU
        || (candidate.energyMicrowattsPerReferenceCPU == model.energyMicrowattsPerReferenceCPU
          && candidate.efficientCapacityPpb > model.efficientCapacityPpb)
        || (candidate.energyMicrowattsPerReferenceCPU == model.energyMicrowattsPerReferenceCPU
          && candidate.efficientCapacityPpb == model.efficientCapacityPpb
          && point.hz < old.hz)
      { best = (candidate, point.hz) }
    } else {
      best = (candidate, point.hz)
    }
  }
  guard let staticEnergy = best?.model else { return nil }
  return HostedSchedulerFrequencyConversion(
    points: points, states: states, staticEnergy: staticEnergy)
}

/// The same conversion with the machine-wide capacity model looked up from
/// the cluster's first CPU. This is a boot-time convenience; composition
/// code that converts every cluster passes the capacity explicitly instead.
func hostedSchedulerFrequencyConversion(
  machine: HostedMachine, cluster: Int
) -> HostedSchedulerFrequencyConversion? {
  guard let capacities = hostedSchedulerCapacityModels(machine: machine),
    let cpus = machine.clusterCPUs(cluster), let representative = cpus.first,
    representative >= 0, representative < capacities.count
  else { return nil }
  return hostedSchedulerFrequencyConversion(
    machine: machine, cluster: cluster, cpuCapacityPpb: capacities[representative].capacityPpb)
}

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
  /// A cluster's operating points as the machine described them, ascending in
  /// the machine's order. Capacity and energy keep the installed model's
  /// cluster-local units; the governor consumes the normalized table below.
  /// Nil for no such cluster.
  public func schedulerFrequencyPoints(cluster: Int) -> [FrequencyPoint]? {
    operatingPoints(cluster: cluster)?.map {
      FrequencyPoint(hz: $0.hz, capacity: $0.capacity, energy: $0.powerMicrowatts)
    }
  }

  /// The cluster's operating points as the governor's exact table. Capacity
  /// is parts per billion of the cluster's fastest point and energy is the
  /// exact cost per machine-reference CPU of throughput, so heterogeneous
  /// clusters do not compare a little CPU's raw power with a big CPU's. Nil
  /// for no such cluster or an unrepresentable machine-wide model.
  public func schedulerNormalizedFrequencyPoints(cluster: Int) -> [FrequencyPoint]? {
    hostedSchedulerFrequencyConversion(machine: self, cluster: cluster)?.points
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
