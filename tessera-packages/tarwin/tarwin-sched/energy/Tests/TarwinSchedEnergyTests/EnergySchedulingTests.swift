import TarwinSched
import Testing

@testable import TarwinSchedEnergy

// Behavioral tests for energy-aware placement, coordinated performance states
// and thermal reaction (Tarwin sections 12.6, 12.7, 26.4). No constant of the
// reference platform is restated here: every input is the test's own fixture
// and every assertion is an observable outcome of the contract.

private func makeOffer(
  online: Bool = true, features: UInt64 = 0xff, capacity: UInt32 = 500_000_000,
  energy: UInt32 = 100, load: UInt32 = 0, efficiency: Bool, idle: Bool = true,
  thermalHeadroom: Bool = true, siblingJob: UInt64 = 0, isolated: Bool = false
) -> CpuOffer {
  CpuOffer(
    online: online, features: features, capacity: capacity, energy: energy, load: load,
    efficiency: efficiency, idle: idle, thermalHeadroom: thermalHeadroom,
    runningSiblingJob: siblingJob, isolatedSiblings: isolated)
}

private func makeState(
  _ performance: UInt32, _ hz: UInt64, _ power: UInt32
) -> CPUPerformanceState {
  CPUPerformanceState(
    performance: performance, frequencyHz: hz,
    domainCapacityPpb: 0, machineCapacityPpb: performance * 1_000_000,
    energyMicrowattsPerReferenceCPU: power, powerMicrowatts: power)
}

// MARK: - Thermal ceiling arithmetic

@Test func thermalCeilingIsExactFloorOfTheFraction() {
  // 1 GHz at 50% must be exactly 500 MHz.
  #expect(thermalFrequencyCeilingHz(maximumFrequencyHz: 1_000_000_000, fractionPpb: 500_000_000) == 500_000_000)
  // A frequency that does not divide evenly rounds down, never up.
  #expect(thermalFrequencyCeilingHz(maximumFrequencyHz: 999_999_999, fractionPpb: 500_000_000) == 499_999_999)
  // The full fraction is the frequency itself.
  #expect(thermalFrequencyCeilingHz(maximumFrequencyHz: 2_400_000_000, fractionPpb: 1_000_000_000) == 2_400_000_000)
}

@Test func thermalCeilingRefusesMalformedInput() {
  #expect(thermalFrequencyCeilingHz(maximumFrequencyHz: 0, fractionPpb: 500_000_000) == nil)
  #expect(thermalFrequencyCeilingHz(maximumFrequencyHz: 1_000_000_000, fractionPpb: 1_000_000_001) == nil)
}

// MARK: - Thermal response ladder validation

private func validLadder() -> ThermalResponseLadder? {
  ThermalResponseLadder(
    nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    fair: ThermalResponseStep(
      frequencyCeilingPpb: 800_000_000, backgroundCapPpb: 500_000_000),
    serious: ThermalResponseStep(
      frequencyCeilingPpb: 600_000_000, backgroundCapPpb: 250_000_000,
      utilityCapPpb: 500_000_000),
    critical: ThermalResponseStep(
      frequencyCeilingPpb: 400_000_000, backgroundCapPpb: 100_000_000,
      utilityCapPpb: 250_000_000, initiatedCapPpb: 500_000_000))
}

@Test func validLadderBuilds() {
  #expect(validLadder() != nil)
}

@Test func ladderRefusesFrequencyRisingWithPressure() {
  #expect(
    ThermalResponseLadder(
      nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
      fair: ThermalResponseStep(frequencyCeilingPpb: 500_000_000),
      serious: ThermalResponseStep(frequencyCeilingPpb: 900_000_000),
      critical: ThermalResponseStep(frequencyCeilingPpb: 400_000_000)) == nil)
}

@Test func ladderRefusesNominalWithRuntimeCaps() {
  // Nominal is the absence of pressure: a cap there contradicts section 26.4.
  #expect(
    ThermalResponseLadder(
      nominal: ThermalResponseStep(
        frequencyCeilingPpb: 1_000_000_000, backgroundCapPpb: 500_000_000),
      fair: ThermalResponseStep(frequencyCeilingPpb: 800_000_000),
      serious: ThermalResponseStep(frequencyCeilingPpb: 600_000_000),
      critical: ThermalResponseStep(frequencyCeilingPpb: 400_000_000)) == nil)
}

@Test func ladderRefusesUtilityTighterThanBackground() {
  // Section 26.4 restricts Background before Utility: within one rung
  // Background must never be allowed more runtime than Utility.
  #expect(
    ThermalResponseLadder(
      nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
      fair: ThermalResponseStep(
        frequencyCeilingPpb: 800_000_000, backgroundCapPpb: 800_000_000,
        utilityCapPpb: 200_000_000),
      serious: ThermalResponseStep(
        frequencyCeilingPpb: 600_000_000, backgroundCapPpb: 100_000_000,
        utilityCapPpb: 100_000_000),
      critical: ThermalResponseStep(
        frequencyCeilingPpb: 400_000_000, backgroundCapPpb: 50_000_000,
        utilityCapPpb: 50_000_000)) == nil)
}

@Test func ladderRefusesCapLooseningWithWorsePressure() {
  #expect(
    ThermalResponseLadder(
      nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
      fair: ThermalResponseStep(
        frequencyCeilingPpb: 800_000_000, backgroundCapPpb: 200_000_000),
      serious: ThermalResponseStep(
        frequencyCeilingPpb: 600_000_000, backgroundCapPpb: 600_000_000),
      critical: ThermalResponseStep(
        frequencyCeilingPpb: 400_000_000, backgroundCapPpb: 600_000_000)) == nil)
}

// MARK: - Cluster thermal reaction

@Test func nominalReactionImposesNoThrottleAndKeepsHeadroom() {
  guard let ladder = validLadder() else { Issue.record("ladder must build"); return }
  guard let reaction = clusterThermalReaction(
    level: .nominal, ladder: ladder, maximumFrequencyHz: 2_000_000_000,
    windowNS: 100_000_000, frequencyEnforced: true)
  else { Issue.record("nominal reaction must compose"); return }
  #expect(reaction.throttlePolicy == nil)
  #expect(reaction.placementHeadroom)
  #expect(reaction.frequencyCeilingHz == 2_000_000_000)
}

@Test func nominalReactionWithoutFrequencyEvidenceHasNoPlacementHeadroom() {
  guard let ladder = validLadder() else { Issue.record("ladder must build"); return }
  guard let reaction = clusterThermalReaction(
    level: .nominal, ladder: ladder, maximumFrequencyHz: 2_000_000_000,
    windowNS: 100_000_000)
  else { Issue.record("nominal reaction must compose"); return }
  #expect(reaction.throttlePolicy == nil)
  #expect(!reaction.frequencyEnforced)
  #expect(!reaction.placementHeadroom)
}

@Test func pressuredReactionOrdersClassCapsAndDropsHeadroom() {
  guard let ladder = validLadder() else { Issue.record("ladder must build"); return }
  guard let reaction = clusterThermalReaction(
    level: .critical, ladder: ladder, maximumFrequencyHz: 2_000_000_000, windowNS: 100_000_000)
  else { Issue.record("critical reaction must compose"); return }
  guard let throttle = reaction.throttlePolicy else {
    Issue.record("critical pressure must install runtime caps")
    return
  }
  // The section 26.4 order: Background tightest, Utility looser, UserInitiated
  // loosest, and no cap at all on UserInteractive or Deadline.
  if let background = throttle.backgroundCapPpb, let utility = throttle.utilityCapPpb {
    #expect(background <= utility)
  } else { Issue.record("critical pressure must cap Background and Utility") }
  if let utility = throttle.utilityCapPpb, let initiated = throttle.initiatedCapPpb {
    #expect(utility <= initiated)
  }
  #expect(!reaction.placementHeadroom)
  // 40% of 2 GHz.
  #expect(reaction.frequencyCeilingHz == 800_000_000)
}

@Test func frequencyOnlyPressureStillDropsPlacementHeadroom() {
  // A rung that caps frequency without runtime caps is still thermal pressure:
  // placement must not migrate discretionary Utility work onto it.
  guard let ladder = ThermalResponseLadder(
    nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    fair: ThermalResponseStep(frequencyCeilingPpb: 700_000_000),
    serious: ThermalResponseStep(frequencyCeilingPpb: 500_000_000),
    critical: ThermalResponseStep(frequencyCeilingPpb: 300_000_000))
  else { Issue.record("ladder must build"); return }
  guard let reaction = clusterThermalReaction(
    level: .fair, ladder: ladder, maximumFrequencyHz: 1_000_000_000, windowNS: 50_000_000)
  else { Issue.record("reaction must compose"); return }
  #expect(reaction.throttlePolicy == nil)
  #expect(!reaction.placementHeadroom)
}

@Test func pressureWithoutNumericCapsStillHasNoPlacementHeadroom() {
  // The platform ladder is evidence, not a generator of restrictions: a
  // malformed-but-monotonic curve can name pressure while imposing no lower
  // ceiling or runtime cap. Even then the pressure is not thermal headroom;
  // only a measured and enforced Nominal reaction may be one.
  guard let ladder = ThermalResponseLadder(
    nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    fair: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    serious: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    critical: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000))
  else { Issue.record("the no-op pressure ladder is monotonic and must build"); return }
  guard let reaction = clusterThermalReaction(
    level: .fair, ladder: ladder, maximumFrequencyHz: 1_000_000_000,
    windowNS: 50_000_000, frequencyEnforced: true)
  else { Issue.record("reaction must compose"); return }
  #expect(reaction.throttlePolicy == nil)
  #expect(reaction.frequencyCeilingPpb == 1_000_000_000)
  #expect(!reaction.placementHeadroom)
}

@Test func reactionRefusesZeroWindow() {
  guard let ladder = validLadder() else { Issue.record("ladder must build"); return }
  #expect(
    clusterThermalReaction(
      level: .serious, ladder: ladder, maximumFrequencyHz: 1_000_000_000, windowNS: 0) == nil)
}

// MARK: - Per-state energy operating choice

@Test func operatingChoicePicksLeastEnergyStateMeetingDemand() {
  // Three states: a cheap slow one, an expensive fast one, and a cheap fast
  // one. Demand the middle capacity: the cheap fast state must win even
  // though the slow one is cheaper, because the slow one cannot meet demand.
  var states = [
    makeState(100, 500_000_000, 20),
    makeState(500, 1_500_000_000, 90),
    makeState(400, 1_200_000_000, 40),
  ]
  states.withUnsafeBufferPointer { buffer in
    guard let choice = selectEnergyOperatingState(
      buffer, demandPpb: 350_000_000, thermalCeilingHz: UInt64.max)
    else { Issue.record("choice must exist"); return }
    #expect(choice.meetsDemand)
    #expect(choice.frequencyHz == 1_200_000_000)
    #expect(choice.energyCost == 40)
  }
}

@Test func operatingChoiceHonorsThermalCeiling() {
  // The state that would meet demand is above the ceiling; the choice must be
  // the best below it even though it cannot meet demand.
  var states = [
    makeState(100, 500_000_000, 20),
    makeState(500, 1_500_000_000, 90),
  ]
  states.withUnsafeBufferPointer { buffer in
    guard let choice = selectEnergyOperatingState(
      buffer, demandPpb: 400_000_000, thermalCeilingHz: 1_000_000_000)
    else { Issue.record("choice must exist"); return }
    #expect(!choice.meetsDemand)
    #expect(choice.frequencyHz == 500_000_000)
  }
}

@Test func operatingChoiceFallsBackToSlowestWhenAllAboveCeiling() {
  var states = [
    makeState(100, 500_000_000, 20),
    makeState(500, 1_500_000_000, 90),
  ]
  states.withUnsafeBufferPointer { buffer in
    guard let choice = selectEnergyOperatingState(
      buffer, demandPpb: 100_000_000, thermalCeilingHz: 100_000_000)
    else { Issue.record("choice must exist"); return }
    #expect(choice.frequencyHz == 500_000_000)
  }
}

@Test func operatingChoiceRefusesMalformedDemand() {
  var states = [makeState(100, 500_000_000, 20)]
  states.withUnsafeBufferPointer { buffer in
    #expect(
      selectEnergyOperatingState(
        buffer, demandPpb: 1_000_000_001, thermalCeilingHz: UInt64.max) == nil)
  }
}

// MARK: - Energy-aware placement policy

private func placementCPU(
  efficiency: Bool, capacity: UInt32, energy: UInt32,
  thermalCeilingHz: UInt64 = .max, idle: Bool = true, headroom: Bool = true,
  cluster: UInt32 = 0
) -> EnergyPlacementCPU {
  EnergyPlacementCPU(
    offer: makeOffer(capacity: capacity, energy: energy, efficiency: efficiency,
      idle: idle, thermalHeadroom: headroom),
    cluster: cluster, states: PerformanceStateRange(offset: 0, count: 0),
    thermalCeilingHz: thermalCeilingHz)
}

@Test func utilityPrefersEfficiencyCores() {
  var cpus = [placementCPU(efficiency: false, capacity: 900_000_000, energy: 50),
              placementCPU(efficiency: true, capacity: 400_000_000, energy: 30)]
  var states: [CPUPerformanceState] = []
  cpus.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0, job: 7,
        qos: SchedClass.utility, demandPpb: 300_000_000, haveEfficiencyCores: true)
      guard case .selected(let cpu, _) = selection else {
        Issue.record("a CPU must be selected")
        return
      }
      #expect(cpu == 1)
    }
  }
}

@Test func interactiveMayUsePerformanceCores() {
  var cpus = [placementCPU(efficiency: true, capacity: 400_000_000, energy: 30),
              placementCPU(efficiency: false, capacity: 900_000_000, energy: 50)]
  var states: [CPUPerformanceState] = []
  cpus.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0, job: 7,
        qos: SchedClass.interactive, demandPpb: 800_000_000, haveEfficiencyCores: true)
      guard case .selected(let cpu, let choice) = selection else {
        Issue.record("a CPU must be selected")
        return
      }
      // Only the performance core meets an 80% demand.
      #expect(cpu == 1)
      #expect(choice.meetsDemand)
    }
  }
}

@Test func backgroundNeverRunsOnPerformanceCores() {
  var cpus = [placementCPU(efficiency: false, capacity: 900_000_000, energy: 50)]
  var states: [CPUPerformanceState] = []
  cpus.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0, job: 7,
        qos: SchedClass.background, demandPpb: 100_000_000, haveEfficiencyCores: true)
      #expect(selection == .noEligibleCPU)
    }
  }
}

@Test func utilityUsesPerformanceCoreOnlyWhenIdleWithThermalHeadroom() {
  // Performance core busy or thermally constrained: not eligible for Utility.
  var busy = [placementCPU(efficiency: false, capacity: 900_000_000, energy: 50, idle: false)]
  var states: [CPUPerformanceState] = []
  busy.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0, job: 7,
        qos: SchedClass.utility, demandPpb: 100_000_000, haveEfficiencyCores: true)
      #expect(selection == .noEligibleCPU)
    }
  }
  var hot = [placementCPU(efficiency: false, capacity: 900_000_000, energy: 50, headroom: false)]
  hot.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0, job: 7,
        qos: SchedClass.utility, demandPpb: 100_000_000, haveEfficiencyCores: true)
      #expect(selection == .noEligibleCPU)
    }
  }
  // Idle with headroom: eligible.
  var free = [placementCPU(efficiency: false, capacity: 900_000_000, energy: 50)]
  free.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0, job: 7,
        qos: SchedClass.utility, demandPpb: 100_000_000, haveEfficiencyCores: true)
      guard case .selected = selection else {
        Issue.record("idle performance core with headroom must accept Utility")
        return
      }
    }
  }
}

@Test func placementRefusesInvalidJob() {
  var cpus = [placementCPU(efficiency: true, capacity: 400_000_000, energy: 30)]
  var states: [CPUPerformanceState] = []
  cpus.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0, job: 0,
        qos: SchedClass.utility, demandPpb: 100_000_000, haveEfficiencyCores: true)
      #expect(selection == .invalidConfiguration)
    }
  }
}

@Test func isaFeatureRequirementConfinesPlacement() {
  // The efficiency core lacks a feature the process's images use.
  var cpus = [
    EnergyPlacementCPU(
      offer: makeOffer(features: 0x0f, capacity: 400_000_000, energy: 30, efficiency: true),
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max),
    EnergyPlacementCPU(
      offer: makeOffer(features: 0xff, capacity: 900_000_000, energy: 50, efficiency: false),
      cluster: 1, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max),
  ]
  var states: [CPUPerformanceState] = []
  cpus.withUnsafeBufferPointer { cpuBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyAwareCPU(
        cpuBuffer, states: stateBuffer, requiredFeatures: 0xf0, job: 7,
        qos: SchedClass.interactive, demandPpb: 100_000_000, haveEfficiencyCores: true)
      guard case .selected(let cpu, _) = selection else {
        Issue.record("the feature-bearing core must be selected")
        return
      }
      #expect(cpu == 1)
    }
  }
}

// MARK: - Performance-state coordination

private struct MachineFixture {
  // Two clusters: cluster 0 has two small CPUs, cluster 1 one big CPU.
  // Frequencies overlap partially so the intersection is observable.
  var firmwareStates: [CPUFirmwarePowerState] = []
  var cpuInputs: [PerformanceCPUInput] = []
  var capacities: [CPUFirmwareCapacity] = []

  init() {
    // Small CPUs (cluster 0): states at 600 MHz/perf 300/30 mW,
    // 1 GHz/perf 500/60 mW.
    for _ in 0..<2 {
      for state in [(300, UInt64(600_000_000), UInt32(30_000)),
                    (500, UInt64(1_000_000_000), UInt32(60_000))] {
        firmwareStates.append(CPUFirmwarePowerState(
          performance: UInt32(state.0), frequencyHz: state.1, powerMicrowatts: state.2)!)
      }
    }
    // Big CPU (cluster 1): 1 GHz/perf 1000/200 mW, 2 GHz/perf 2000/600 mW.
    for state in [(1000, UInt64(1_000_000_000), UInt32(200_000)),
                  (2000, UInt64(2_000_000_000), UInt32(600_000))] {
      firmwareStates.append(CPUFirmwarePowerState(
        performance: UInt32(state.0), frequencyHz: state.1, powerMicrowatts: state.2)!)
    }
    cpuInputs = [
      PerformanceCPUInput(cluster: 0, states: PerformanceStateRange(offset: 0, count: 2)),
      PerformanceCPUInput(cluster: 0, states: PerformanceStateRange(offset: 2, count: 2)),
      PerformanceCPUInput(cluster: 1, states: PerformanceStateRange(offset: 4, count: 2)),
    ]
    capacities = [
      CPUFirmwareCapacity.acpiCPPC(highestPerformance: 500, nominalPerformance: 400)!,
      CPUFirmwareCapacity.acpiCPPC(highestPerformance: 500, nominalPerformance: 400)!,
      CPUFirmwareCapacity.acpiCPPC(highestPerformance: 2000, nominalPerformance: 1600)!,
    ]
  }
}

@Test func coordinationBuildsMachineModelAndIntersectsClusterFrequencies() {
  let fixture = MachineFixture()
  var normalized = [CPUPerformanceState](
    repeating: CPUPerformanceState(
      performance: 0, frequencyHz: 0, domainCapacityPpb: 0, machineCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0, powerMicrowatts: 0),
    count: fixture.firmwareStates.count)
  var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0),
    count: fixture.firmwareStates.count)
  var capacityModels = [CPUCapacityModel](repeating: CPUCapacityModel(), count: 3)
  var staticEnergy = [CPUStaticEnergyModel](
    repeating: CPUStaticEnergyModel(capacityPpb: 0, efficientCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0),
    count: 3)
  var domains = [ClusterFrequencyDomain](repeating: ClusterFrequencyDomain(), count: 2)
  var heads = [UInt16](repeating: 0, count: 2)
  var next = [UInt16](repeating: 0, count: 3)

  let build = fixture.cpuInputs.withUnsafeBufferPointer { cpuBuffer in
    fixture.capacities.withUnsafeBufferPointer { capacityBuffer in
      fixture.firmwareStates.withUnsafeBufferPointer { firmwareBuffer in
        normalized.withUnsafeMutableBufferPointer { normalizedBuffer in
          points.withUnsafeMutableBufferPointer { pointBuffer in
            capacityModels.withUnsafeMutableBufferPointer { capacityModelsBuffer in
              staticEnergy.withUnsafeMutableBufferPointer { staticEnergyBuffer in
                domains.withUnsafeMutableBufferPointer { domainBuffer in
                  heads.withUnsafeMutableBufferPointer { headsBuffer in
                    next.withUnsafeMutableBufferPointer { nextBuffer in
                      buildPerformanceStateCoordination(
                        cpus: cpuBuffer, capacities: capacityBuffer,
                        firmwareStates: firmwareBuffer,
                        normalizedStates: normalizedBuffer,
                        clusterPoints: pointBuffer,
                        capacityModels: capacityModelsBuffer,
                        staticEnergyModels: staticEnergyBuffer,
                        clusterDomains: domainBuffer,
                        clusterHeads: headsBuffer, nextCPU: nextBuffer)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  guard case .built(let clusterCount, let stateCount, let pointCount) = build else {
    Issue.record("the well-formed machine must build")
    return
  }
  #expect(clusterCount == 2)
  #expect(stateCount == fixture.firmwareStates.count)

  // Cluster 0's shared frequencies are exactly {600 MHz, 1 GHz}; cluster 1's
  // are {1 GHz, 2 GHz}. Total coordinated points: 4.
  #expect(pointCount == 4)
  // Points within each cluster domain ascend in frequency.
  for domain in domains {
    var previous = UInt64(0)
    for index in domain.pointOffset..<(domain.pointOffset + domain.pointCount) {
      let point = points[Int(index)]
      #expect(point.hz > previous)
      #expect(point.hz != 0)
      #expect(point.capacity != 0)
      #expect(point.energy != 0)
      previous = point.hz
    }
    // The strongest coordinated point is the domain's maximum frequency.
    #expect(points[Int(domain.pointOffset + domain.pointCount - 1)].hz == domain.maximumFrequencyHz)
  }
  // The small CPUs' maximum frequency is 1 GHz; the big CPU's is 2 GHz.
  #expect(domains[0].maximumFrequencyHz == 1_000_000_000)
  #expect(domains[1].maximumFrequencyHz == 2_000_000_000)
  // The strongest point of each cluster carries the full normalized capacity.
  #expect(points[Int(domains[0].pointOffset + domains[0].pointCount - 1)].capacity == 1_000_000_000)
  // The big CPU has higher machine capacity than a small one.
  #expect(capacityModels[2].capacityPpb > capacityModels[0].capacityPpb)
  // Every static energy model is populated from the CPU's best state.
  for model in staticEnergy {
    #expect(model.capacityPpb != 0)
    #expect(model.energyMicrowattsPerReferenceCPU != 0)
  }
}

@Test func coordinationRefusesClusterWithNoCommonFrequency() {
  // Two CPUs in one cluster whose firmware tables share no frequency cannot
  // be coordinated truthfully.
  var firmwareStates = [
    CPUFirmwarePowerState(performance: 300, frequencyHz: 600_000_000, powerMicrowatts: 30_000)!,
    CPUFirmwarePowerState(performance: 300, frequencyHz: 700_000_000, powerMicrowatts: 30_000)!,
  ]
  var cpuInputs = [
    PerformanceCPUInput(cluster: 0, states: PerformanceStateRange(offset: 0, count: 1)),
    PerformanceCPUInput(cluster: 0, states: PerformanceStateRange(offset: 1, count: 1)),
  ]
  var capacities = [
    CPUFirmwareCapacity.acpiCPPC(highestPerformance: 300, nominalPerformance: 300)!,
    CPUFirmwareCapacity.acpiCPPC(highestPerformance: 300, nominalPerformance: 300)!,
  ]
  var normalized = [CPUPerformanceState](
    repeating: CPUPerformanceState(
      performance: 0, frequencyHz: 0, domainCapacityPpb: 0, machineCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0, powerMicrowatts: 0),
    count: 2)
  var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0), count: 2)
  var capacityModels = [CPUCapacityModel](repeating: CPUCapacityModel(), count: 2)
  var staticEnergy = [CPUStaticEnergyModel](
    repeating: CPUStaticEnergyModel(capacityPpb: 0, efficientCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0),
    count: 2)
  var domains = [ClusterFrequencyDomain](repeating: ClusterFrequencyDomain(), count: 1)
  var heads = [UInt16](repeating: 0, count: 1)
  var next = [UInt16](repeating: 0, count: 2)

  let build = cpuInputs.withUnsafeBufferPointer { cpuBuffer in
    capacities.withUnsafeBufferPointer { capacityBuffer in
      firmwareStates.withUnsafeBufferPointer { firmwareBuffer in
        normalized.withUnsafeMutableBufferPointer { normalizedBuffer in
          points.withUnsafeMutableBufferPointer { pointBuffer in
            capacityModels.withUnsafeMutableBufferPointer { capacityModelsBuffer in
              staticEnergy.withUnsafeMutableBufferPointer { staticEnergyBuffer in
                domains.withUnsafeMutableBufferPointer { domainBuffer in
                  heads.withUnsafeMutableBufferPointer { headsBuffer in
                    next.withUnsafeMutableBufferPointer { nextBuffer in
                      buildPerformanceStateCoordination(
                        cpus: cpuBuffer, capacities: capacityBuffer,
                        firmwareStates: firmwareBuffer,
                        normalizedStates: normalizedBuffer,
                        clusterPoints: pointBuffer,
                        capacityModels: capacityModelsBuffer,
                        staticEnergyModels: staticEnergyBuffer,
                        clusterDomains: domainBuffer,
                        clusterHeads: headsBuffer, nextCPU: nextBuffer)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  guard case .refused(let failure) = build else {
    Issue.record("a frequency-disjoint cluster must be refused")
    return
  }
  #expect(failure == .noCommonFrequency(cluster: 0))
}

@Test func coordinationRefusesNoncompactClusters() {
  var firmwareStates = [
    CPUFirmwarePowerState(performance: 300, frequencyHz: 600_000_000, powerMicrowatts: 30_000)!
  ]
  var cpuInputs = [
    PerformanceCPUInput(cluster: 3, states: PerformanceStateRange(offset: 0, count: 1))
  ]
  var capacities = [
    CPUFirmwareCapacity.acpiCPPC(highestPerformance: 300, nominalPerformance: 300)!
  ]
  var normalized = [CPUPerformanceState](
    repeating: CPUPerformanceState(
      performance: 0, frequencyHz: 0, domainCapacityPpb: 0, machineCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0, powerMicrowatts: 0),
    count: 1)
  var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0), count: 1)
  var capacityModels = [CPUCapacityModel](repeating: CPUCapacityModel(), count: 1)
  var staticEnergy = [CPUStaticEnergyModel](
    repeating: CPUStaticEnergyModel(capacityPpb: 0, efficientCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0),
    count: 1)
  var domains = [ClusterFrequencyDomain](repeating: ClusterFrequencyDomain(), count: 1)
  var heads = [UInt16](repeating: 0, count: 1)
  var next = [UInt16](repeating: 0, count: 1)

  let build = cpuInputs.withUnsafeBufferPointer { cpuBuffer in
    capacities.withUnsafeBufferPointer { capacityBuffer in
      firmwareStates.withUnsafeBufferPointer { firmwareBuffer in
        normalized.withUnsafeMutableBufferPointer { normalizedBuffer in
          points.withUnsafeMutableBufferPointer { pointBuffer in
            capacityModels.withUnsafeMutableBufferPointer { capacityModelsBuffer in
              staticEnergy.withUnsafeMutableBufferPointer { staticEnergyBuffer in
                domains.withUnsafeMutableBufferPointer { domainBuffer in
                  heads.withUnsafeMutableBufferPointer { headsBuffer in
                    next.withUnsafeMutableBufferPointer { nextBuffer in
                      buildPerformanceStateCoordination(
                        cpus: cpuBuffer, capacities: capacityBuffer,
                        firmwareStates: firmwareBuffer,
                        normalizedStates: normalizedBuffer,
                        clusterPoints: pointBuffer,
                        capacityModels: capacityModelsBuffer,
                        staticEnergyModels: staticEnergyBuffer,
                        clusterDomains: domainBuffer,
                        clusterHeads: headsBuffer, nextCPU: nextBuffer)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  guard case .refused = build else {
    Issue.record("a noncompact cluster numbering must be refused")
    return
  }
}
