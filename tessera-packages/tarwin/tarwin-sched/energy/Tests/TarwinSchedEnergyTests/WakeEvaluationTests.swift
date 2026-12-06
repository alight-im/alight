import TarwinSched
import Testing

@testable import TarwinSchedEnergy

private func wakeState(
  performance: UInt32, hz: UInt64, machineCapacityPpb: UInt32, energy: UInt32
) -> CPUPerformanceState {
  CPUPerformanceState(
    performance: performance, frequencyHz: hz, domainCapacityPpb: machineCapacityPpb,
    machineCapacityPpb: machineCapacityPpb, energyMicrowattsPerReferenceCPU: energy,
    powerMicrowatts: energy)
}

private func wakeCPU(range: PerformanceStateRange, cluster: UInt32 = 0) -> EnergyPlacementCPU {
  EnergyPlacementCPU(
    offer: CpuOffer(
      online: true, features: 0, capacity: 500_000_000, energy: 99, load: 0,
      efficiency: false, idle: true, thermalHeadroom: true,
      runningSiblingJob: 0, isolatedSiblings: false),
    cluster: cluster, states: range, thermalCeilingHz: .max)
}

@Test func wakeEvaluationChoosesLeastEnergyStateThatMeetsDemand() throws {
  let states = [
    wakeState(performance: 200, hz: 1_000_000_000, machineCapacityPpb: 200_000_000, energy: 10),
    wakeState(performance: 500, hz: 2_000_000_000, machineCapacityPpb: 500_000_000, energy: 8),
    wakeState(performance: 700, hz: 3_000_000_000, machineCapacityPpb: 700_000_000, energy: 20),
  ]
  let cpus = [wakeCPU(range: PerformanceStateRange(offset: 0, count: 3))]
  try states.withUnsafeBufferPointer { stateBuffer in
    try cpus.withUnsafeBufferPointer { cpuBuffer in
      let table = try #require(EnergyWakeEvaluationTable(cpus: cpuBuffer, states: stateBuffer))
      let evaluation = try #require(table.wakeEvaluation(
        cpu: 0, demandPpb: 500_000_000, thermalCeilingHz: .max))
      #expect(
        evaluation == SchedulerWakeEnergyEvaluation(
          meetsDemand: true, machineCapacityPpb: 500_000_000, energyCost: 8))
    }
  }
}

@Test func wakeEvaluationAppliesThePresentThermalCeiling() throws {
  let states = [
    wakeState(performance: 200, hz: 1_000_000_000, machineCapacityPpb: 200_000_000, energy: 5),
    wakeState(performance: 700, hz: 3_000_000_000, machineCapacityPpb: 700_000_000, energy: 9),
  ]
  let cpus = [wakeCPU(range: PerformanceStateRange(offset: 0, count: 2), cluster: 3)]
  try states.withUnsafeBufferPointer { stateBuffer in
    try cpus.withUnsafeBufferPointer { cpuBuffer in
      let table = try #require(EnergyWakeEvaluationTable(cpus: cpuBuffer, states: stateBuffer))
      let cool = try #require(table.wakeEvaluation(cpu: 0, demandPpb: 500_000_000) { cluster in
        #expect(cluster == 3)
        return .max
      })
      let hot = try #require(table.wakeEvaluation(cpu: 0, demandPpb: 500_000_000) { _ in
        1_000_000_000
      })
      #expect(cool.machineCapacityPpb == 700_000_000)
      #expect(cool.meetsDemand == true)
      #expect(hot.machineCapacityPpb == 200_000_000)
      #expect(hot.meetsDemand == false)
      #expect(hot.energyCost == 5)
    }
  }
}

@Test func wakeEvaluationTableRefusesMalformedPinnedRanges() {
  let states = [wakeState(performance: 1, hz: 1, machineCapacityPpb: 1, energy: 1)]
  let cpus = [wakeCPU(range: PerformanceStateRange(offset: 0, count: 2))]
  states.withUnsafeBufferPointer { stateBuffer in
    cpus.withUnsafeBufferPointer { cpuBuffer in
      #expect(EnergyWakeEvaluationTable(cpus: cpuBuffer, states: stateBuffer) == nil)
    }
  }
}

@Test func wakeEvaluationRejectsACPUOutsideTheMachine() throws {
  let states = [wakeState(performance: 1, hz: 1, machineCapacityPpb: 1, energy: 1)]
  let cpus = [wakeCPU(range: PerformanceStateRange(offset: 0, count: 1))]
  try states.withUnsafeBufferPointer { stateBuffer in
    try cpus.withUnsafeBufferPointer { cpuBuffer in
      let table = try #require(EnergyWakeEvaluationTable(cpus: cpuBuffer, states: stateBuffer))
      #expect(table.wakeEvaluation(cpu: 1, demandPpb: 1, thermalCeilingHz: .max) == nil)
      #expect(table.wakeEvaluation(cpu: -1, demandPpb: 1, thermalCeilingHz: .max) == nil)
    }
  }
}
