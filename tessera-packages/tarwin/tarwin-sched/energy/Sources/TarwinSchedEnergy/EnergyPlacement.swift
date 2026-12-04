import TarwinSched

/// The operating state a CPU would use for one demand under one thermal
/// ceiling. `machineCapacityPpb` is invariant work capacity in the machine-wide
/// scale, not the per-cluster governor scale. `energyCost` is the exact
/// model's microwatts per machine-reference CPU at that state; for an
/// unmodelled CPU it is the static energy summary the composition already
/// publishes in `CpuOffer.energy`.
public struct EnergyOperatingChoice: Equatable, Sendable {
  public let stateIndex: Int?
  public let frequencyHz: UInt64
  public let meetsDemand: Bool
  public let machineCapacityPpb: UInt32
  public let energyCost: UInt32
  public let modelled: Bool

  @_semantics("tarwin.context.any")
  public init(
    stateIndex: Int?, frequencyHz: UInt64, meetsDemand: Bool,
    machineCapacityPpb: UInt32, energyCost: UInt32, modelled: Bool
  ) {
    self.stateIndex = stateIndex
    self.frequencyHz = frequencyHz
    self.meetsDemand = meetsDemand
    self.machineCapacityPpb = machineCapacityPpb
    self.energyCost = energyCost
    self.modelled = modelled
  }
}

/// Choose the least-energy normalized state that can meet `demandPpb` under
/// `thermalCeilingHz`. When none meets demand choose the greatest available
/// capacity; equal outcomes choose lower energy and then lower frequency.
/// When every state is above the ceiling, choose the slowest state exactly as
/// cluster frequency control does: the hardware cannot honor the ceiling, so
/// placement must reason about the least damaging state rather than pretend
/// the CPU cannot run.
// Invariant: The returned index comes only from the buffer's own `indices`.
@_semantics("tarwin.context.any")
public func selectEnergyOperatingState(
  _ states: UnsafeBufferPointer<CPUPerformanceState>, demandPpb: UInt32,
  thermalCeilingHz: UInt64
) -> EnergyOperatingChoice? {
  guard demandPpb <= 1_000_000_000, !states.isEmpty else { return nil }
  var meeting: Int?
  var fallback: Int?
  var slowest = -1
  for index in states.indices {
    let state = unsafe states[index]
    guard state.frequencyHz != 0, state.machineCapacityPpb != 0 else { continue }
    if slowest < 0 {
      slowest = index
    } else if unsafe state.frequencyHz < states[slowest].frequencyHz {
      slowest = index
    }
    guard state.frequencyHz <= thermalCeilingHz else { continue }
    let meets = state.machineCapacityPpb >= demandPpb
    if meets {
      if let oldIndex = meeting {
        let old = unsafe states[oldIndex]
        if state.energyMicrowattsPerReferenceCPU < old.energyMicrowattsPerReferenceCPU
          || (state.energyMicrowattsPerReferenceCPU == old.energyMicrowattsPerReferenceCPU
            && state.frequencyHz < old.frequencyHz)
        { meeting = index }
      } else {
        meeting = index
      }
    } else if let oldIndex = fallback {
      let old = unsafe states[oldIndex]
      if state.machineCapacityPpb > old.machineCapacityPpb
        || (state.machineCapacityPpb == old.machineCapacityPpb
          && state.energyMicrowattsPerReferenceCPU < old.energyMicrowattsPerReferenceCPU)
        || (state.machineCapacityPpb == old.machineCapacityPpb
          && state.energyMicrowattsPerReferenceCPU == old.energyMicrowattsPerReferenceCPU
          && state.frequencyHz < old.frequencyHz)
      { fallback = index }
    } else {
      fallback = index
    }
  }
  let selected = meeting ?? fallback ?? (slowest >= 0 ? slowest : nil)
  guard let index = selected else { return nil }
  let state = unsafe states[index]
  return EnergyOperatingChoice(
    stateIndex: index, frequencyHz: state.frequencyHz,
    meetsDemand: state.machineCapacityPpb >= demandPpb,
    machineCapacityPpb: state.machineCapacityPpb,
    energyCost: state.energyMicrowattsPerReferenceCPU, modelled: true)
}

/// One CPU offered to energy-aware placement. `states` names the CPU's
/// normalized performance table in flattened storage. An empty range means the
/// platform supplied no power-state energy evidence for the CPU; the static
/// `offer.energy` value is then used as evidence instead of inventing a cost.
public struct EnergyPlacementCPU {
  public let offer: CpuOffer
  public let cluster: UInt32
  public let states: PerformanceStateRange
  public let thermalCeilingHz: UInt64

  @_semantics("tarwin.context.any")
  public init(
    offer: CpuOffer, cluster: UInt32, states: PerformanceStateRange,
    thermalCeilingHz: UInt64
  ) {
    self.offer = offer
    self.cluster = cluster
    self.states = states
    self.thermalCeilingHz = thermalCeilingHz
  }
}

public enum EnergyPlacementSelection: Equatable, Sendable {
  case selected(cpu: Int, choice: EnergyOperatingChoice)
  case noEligibleCPU
  case invalidConfiguration
}

private struct EnergyPlacementRank {
  var choice: EnergyOperatingChoice
  var preferred: Bool
  var staticEnergy: UInt32
  var load: UInt32

  @_semantics("tarwin.context.any")
  func before(_ other: EnergyPlacementRank) -> Bool {
    if choice.meetsDemand != other.choice.meetsDemand { return choice.meetsDemand }
    if !choice.meetsDemand, choice.machineCapacityPpb != other.choice.machineCapacityPpb {
      return choice.machineCapacityPpb > other.choice.machineCapacityPpb
    }
    if preferred != other.preferred { return preferred }
    if choice.energyCost != other.choice.energyCost {
      return choice.energyCost < other.choice.energyCost
    }
    if staticEnergy != other.staticEnergy { return staticEnergy < other.staticEnergy }
    return load < other.load
  }
}

/// Evaluate one CPU at the frequency it would need for a demand. Modelled
/// CPUs use their exact normalized operating state; unmodelled CPUs use their
/// published maximum capacity and static energy. The result is never a
/// fabricated power measurement: `modelled` remains false when no operating
/// table exists.
// Invariant: The state range is checked against `states` before any slice is
// formed, so the returned slice reads only flattened storage.
@_semantics("tarwin.context.any")
public func evaluateEnergyPlacementCPU(
  _ cpu: EnergyPlacementCPU, states: UnsafeBufferPointer<CPUPerformanceState>,
  demandPpb: UInt32
) -> EnergyOperatingChoice? {
  guard demandPpb <= 1_000_000_000 else { return nil }
  if cpu.states.count == 0 {
    guard cpu.offer.capacity != 0 else { return nil }
    return EnergyOperatingChoice(
      stateIndex: nil, frequencyHz: 0, meetsDemand: cpu.offer.capacity >= demandPpb,
      machineCapacityPpb: cpu.offer.capacity, energyCost: cpu.offer.energy,
      modelled: false)
  }
  guard let slice = unsafe normalizedPerformanceStates(cpu.states, in: states),
    let choice = unsafe selectEnergyOperatingState(
      slice, demandPpb: demandPpb, thermalCeilingHz: cpu.thermalCeilingHz)
  else { return nil }
  return choice
}

/// Choose a wake CPU by section 12.6 with exact per-state energy evidence.
/// This is the policy oracle and small-composition selector: it examines the
/// candidates it is given. The SMP coordinator's placement board remains the
/// scalable fan-out mechanism; because CPUs with identical placement
/// properties share one class, a composition can evaluate one representative
/// of a class and use this ranking as the class tier without scanning every
/// member. The hard feature, isolation, Background-efficiency and Utility
/// thermal-headroom filters are exactly `cpuEligible`.
// Invariant: Candidate indexes come from `cpus.indices`; each state range is
// validated by `evaluateEnergyPlacementCPU` before use.
@_semantics("tarwin.context.any")
public func selectEnergyAwareCPU(
  _ cpus: UnsafeBufferPointer<EnergyPlacementCPU>,
  states: UnsafeBufferPointer<CPUPerformanceState>,
  requiredFeatures: UInt64, job: UInt64, qos: UInt8, demandPpb: UInt32,
  haveEfficiencyCores: Bool
) -> EnergyPlacementSelection {
  guard job != 0, demandPpb <= 1_000_000_000,
    (SchedClass.background...SchedClass.deadline).contains(qos)
  else { return .invalidConfiguration }
  var best: Int?
  var bestRank: EnergyPlacementRank?
  var sawMalformed = false
  for index in cpus.indices {
    let candidate = unsafe cpus[index]
    guard cpuEligible(
      candidate.offer, requiredFeatures, job, qos, 0, haveEfficiencyCores)
    else { continue }
    guard let choice = unsafe evaluateEnergyPlacementCPU(
      candidate, states: states, demandPpb: demandPpb)
    else {
      sawMalformed = true
      continue
    }
    let rank = EnergyPlacementRank(
      choice: choice,
      preferred: qos == SchedClass.utility && candidate.offer.efficiency,
      staticEnergy: candidate.offer.energy, load: candidate.offer.load)
    if let oldIndex = best, let old = bestRank {
      if rank.before(old) || (!old.before(rank) && index < oldIndex) {
        best = index
        bestRank = rank
      }
    } else {
      best = index
      bestRank = rank
    }
  }
  if let best, let choice = bestRank?.choice {
    return .selected(cpu: best, choice: choice)
  }
  return sawMalformed ? .invalidConfiguration : .noEligibleCPU
}
