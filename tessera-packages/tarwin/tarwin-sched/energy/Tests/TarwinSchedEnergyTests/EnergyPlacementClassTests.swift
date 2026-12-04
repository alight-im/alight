import TarwinSched
import Testing

@testable import TarwinSchedEnergy

// Behavioral tests for the placement-class composition: boot-time grouping,
// class-level energy ranking and the dynamic member pick.

private func classOffer(
  online: Bool = true, features: UInt64 = 0xff, capacity: UInt32 = 500_000_000,
  energy: UInt32 = 100, load: UInt32 = 0, efficiency: Bool, idle: Bool = true,
  thermalHeadroom: Bool = true, siblingJob: UInt64 = 0, isolated: Bool = false
) -> CpuOffer {
  CpuOffer(
    online: online, features: features, capacity: capacity, energy: energy, load: load,
    efficiency: efficiency, idle: idle, thermalHeadroom: thermalHeadroom,
    runningSiblingJob: siblingJob, isolatedSiblings: isolated)
}

private func classKey(
  features: UInt64 = 0xff, capacity: UInt32 = 500_000_000, energy: UInt32 = 100,
  efficiency: Bool, isolated: Bool = false, cluster: UInt32 = 0,
  stateOffset: UInt32 = 0, stateCount: UInt32 = 0
) -> EnergyPlacementClassKey {
  EnergyPlacementClassKey(
    features: features, capacity: capacity, energy: energy, efficiency: efficiency,
    isolatedSiblings: isolated, cluster: cluster, stateOffset: stateOffset,
    stateCount: stateCount)
}

private func buildClasses(
  _ keys: [EnergyPlacementClassKey]
) -> (classOf: [UInt16], members: [UInt16], offsets: [UInt32], counts: [UInt32],
      representatives: [UInt16], classCount: Int)? {
  var classOf = [UInt16](repeating: 0, count: keys.count)
  var members = [UInt16](repeating: 0, count: keys.count)
  var offsets = [UInt32](repeating: 0, count: keys.count)
  var counts = [UInt32](repeating: 0, count: keys.count)
  var representatives = [UInt16](repeating: 0, count: keys.count)
  let build = keys.withUnsafeBufferPointer { keyBuffer in
    classOf.withUnsafeMutableBufferPointer { classOfBuffer in
      members.withUnsafeMutableBufferPointer { membersBuffer in
        offsets.withUnsafeMutableBufferPointer { offsetsBuffer in
          counts.withUnsafeMutableBufferPointer { countsBuffer in
            representatives.withUnsafeMutableBufferPointer { representativesBuffer in
              buildEnergyPlacementClasses(
                keys: keyBuffer, classOfCPU: classOfBuffer, members: membersBuffer,
                memberOffsets: offsetsBuffer, memberCounts: countsBuffer,
                representativeOfClass: representativesBuffer)
            }
          }
        }
      }
    }
  }
  guard case .built(let classCount) = build else { return nil }
  return (classOf, members, offsets, counts, representatives, classCount)
}

private func buildClassesComparing(
  _ keys: [EnergyPlacementClassKey], states: [CPUPerformanceState]
) -> (classOf: [UInt16], members: [UInt16], offsets: [UInt32], counts: [UInt32],
      representatives: [UInt16], classCount: Int)? {
  var classOf = [UInt16](repeating: 0, count: keys.count)
  var members = [UInt16](repeating: 0, count: keys.count)
  var offsets = [UInt32](repeating: 0, count: keys.count)
  var counts = [UInt32](repeating: 0, count: keys.count)
  var representatives = [UInt16](repeating: 0, count: keys.count)
  let build = keys.withUnsafeBufferPointer { keyBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      classOf.withUnsafeMutableBufferPointer { classOfBuffer in
        members.withUnsafeMutableBufferPointer { membersBuffer in
          offsets.withUnsafeMutableBufferPointer { offsetsBuffer in
            counts.withUnsafeMutableBufferPointer { countsBuffer in
              representatives.withUnsafeMutableBufferPointer { representativesBuffer in
                buildEnergyPlacementClassesComparingStates(
                  keys: keyBuffer, states: stateBuffer,
                  classOfCPU: classOfBuffer, members: membersBuffer,
                  memberOffsets: offsetsBuffer, memberCounts: countsBuffer,
                  representativeOfClass: representativesBuffer)
              }
            }
          }
        }
      }
    }
  }
  guard case .built(let classCount) = build else { return nil }
  return (classOf, members, offsets, counts, representatives, classCount)
}

private func placementState(_ performance: UInt32, _ hz: UInt64, _ power: UInt32) -> CPUPerformanceState {
  CPUPerformanceState(
    performance: performance, frequencyHz: hz,
    domainCapacityPpb: performance * 1_000_000, machineCapacityPpb: performance * 1_000_000,
    energyMicrowattsPerReferenceCPU: power, powerMicrowatts: power)
}

@Test func identicalCPUsShareOneClass() {
  let keys = (0..<4).map { _ in classKey(efficiency: true) }
  guard let built = buildClasses(keys) else { Issue.record("build must succeed"); return }
  #expect(built.classCount == 1)
  #expect(Set(built.classOf) == [0])
  // The member list holds every CPU in order.
  let members = built.members[0..<4].map { Int($0) }
  #expect(members == [0, 1, 2, 3])
  #expect(built.counts[0] == 4)
  #expect(built.representatives[0] == 0)
}

@Test func copiedStateTablesShareOneClassWhenComparedByContent() {
  // Two flattened copies of the same firmware table must not split otherwise
  // identical CPUs into two classes. Storage position is not a placement
  // property; the table's content is.
  let state = placementState(500, 1_000_000_000, 40)
  let keys = [
    classKey(efficiency: true, stateOffset: 0, stateCount: 1),
    classKey(efficiency: true, stateOffset: 1, stateCount: 1),
  ]
  guard let built = buildClassesComparing(keys, states: [state, state]) else {
    Issue.record("content-aware build must succeed")
    return
  }
  #expect(built.classCount == 1)
  #expect(built.classOf[0] == built.classOf[1])
}

@Test func differentStateTableContentDoesNotShareOneClass() {
  let slow = placementState(400, 800_000_000, 30)
  let fast = placementState(500, 1_000_000_000, 40)
  let keys = [
    classKey(efficiency: true, stateOffset: 0, stateCount: 1),
    classKey(efficiency: true, stateOffset: 1, stateCount: 1),
  ]
  guard let built = buildClassesComparing(keys, states: [slow, fast]) else {
    Issue.record("content-aware build must succeed")
    return
  }
  #expect(built.classCount == 2)
  #expect(built.classOf[0] != built.classOf[1])
}

@Test func emptyStateRangesShareOneClassWhateverTheirStoragePositions() {
  // Empty means the platform supplied no per-state table. Its offset is not
  // content and cannot be a placement difference.
  let keys = [
    classKey(efficiency: true, stateOffset: 0, stateCount: 0),
    classKey(efficiency: true, stateOffset: 1, stateCount: 0),
  ]
  guard let built = buildClassesComparing(keys, states: [placementState(1, 1, 1)]) else {
    Issue.record("content-aware build must succeed")
    return
  }
  #expect(built.classCount == 1)
}

@Test func heterogeneousMachineGroupsByEveryPlacementProperty() {
  // Four CPUs: two efficiency twins, one performance CPU, one CPU identical
  // to the performance one except for its frequency cluster.
  let keys = [
    classKey(efficiency: true, cluster: 0),
    classKey(capacity: 900_000_000, energy: 50, efficiency: false, cluster: 1),
    classKey(efficiency: true, cluster: 0),
    classKey(capacity: 900_000_000, energy: 50, efficiency: false, cluster: 2),
  ]
  guard let built = buildClasses(keys) else { Issue.record("build must succeed"); return }
  #expect(built.classCount == 3)
  // The twins share a class; the two performance CPUs do not.
  #expect(built.classOf[0] == built.classOf[2])
  #expect(built.classOf[1] != built.classOf[0])
  #expect(built.classOf[3] != built.classOf[1])
  // Members of the twin class are exactly CPUs 0 and 2.
  let twinClass = Int(built.classOf[0])
  let start = Int(built.offsets[twinClass])
  let count = Int(built.counts[twinClass])
  #expect(count == 2)
  #expect(Set(built.members[start..<(start + count)].map { Int($0) }) == [0, 2])
}

@Test func classSelectionRanksEnergyNotMachineSize() {
  // Two classes: cheap efficiency twins and expensive performance cores. A
  // Utility wake must choose the efficiency class.
  var representatives = [
    EnergyPlacementCPU(
      offer: classOffer(capacity: 900_000_000, energy: 50, efficiency: false),
      cluster: 1, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max),
    EnergyPlacementCPU(
      offer: classOffer(capacity: 400_000_000, energy: 30, efficiency: true),
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max),
  ]
  var states: [CPUPerformanceState] = []
  representatives.withUnsafeBufferPointer { repBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyPlacementClass(
        representatives: repBuffer, states: stateBuffer, requiredFeatures: 0,
        qos: SchedClass.utility, demandPpb: 200_000_000, haveEfficiencyCores: true)
      guard case .selected(let classIndex, _) = selection else {
        Issue.record("a class must be selected")
        return
      }
      #expect(classIndex == 1)
    }
  }
}

@Test func classSelectionKeepsClassWhoseRepresentativeIsBusy() {
  // The representative of the efficiency class is offline: the class must
  // still win, because another member may be free. Dynamic filtering belongs
  // to the member pick.
  var representatives = [
    EnergyPlacementCPU(
      offer: classOffer(online: false, capacity: 400_000_000, energy: 30, efficiency: true),
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max),
  ]
  var states: [CPUPerformanceState] = []
  representatives.withUnsafeBufferPointer { repBuffer in
    states.withUnsafeBufferPointer { stateBuffer in
      let selection = selectEnergyPlacementClass(
        representatives: repBuffer, states: stateBuffer, requiredFeatures: 0,
        qos: SchedClass.utility, demandPpb: 200_000_000, haveEfficiencyCores: true)
      guard case .selected = selection else {
        Issue.record("a busy representative must not eliminate its class")
        return
      }
    }
  }
}

@Test func memberPickAppliesDynamicRules() {
  // One efficiency class of three CPUs: CPU 0 offline, CPU 1 busy with more
  // load than CPU 2. The pick must choose CPU 2.
  var memberCPUs: [UInt16] = [0, 1, 2]
  var offers = [
    classOffer(online: false, capacity: 400_000_000, energy: 30, efficiency: true),
    classOffer(capacity: 400_000_000, energy: 30, load: 5, efficiency: true),
    classOffer(capacity: 400_000_000, energy: 30, load: 2, efficiency: true),
  ]
  memberCPUs.withUnsafeBufferPointer { memberBuffer in
    offers.withUnsafeBufferPointer { offerBuffer in
      let cpu = selectEnergyClassMember(
        memberCPUs: memberBuffer, offers: offerBuffer, requiredFeatures: 0, job: 9,
        qos: SchedClass.utility, demandPpb: 100_000_000, haveEfficiencyCores: true)
      #expect(cpu == 2)
    }
  }
}

@Test func memberPickRefusesWrongJobOrClass() {
  var memberCPUs: [UInt16] = [0]
  var offers = [classOffer(capacity: 400_000_000, energy: 30, efficiency: true)]
  memberCPUs.withUnsafeBufferPointer { memberBuffer in
    offers.withUnsafeBufferPointer { offerBuffer in
      #expect(
        selectEnergyClassMember(
          memberCPUs: memberBuffer, offers: offerBuffer, requiredFeatures: 0, job: 0,
          qos: SchedClass.utility, demandPpb: 100_000_000, haveEfficiencyCores: true) == nil)
    }
  }
}

@Test func classBuildRefusesMalformedStorage() {
  let keys = [classKey(efficiency: true)]
  var tiny = [UInt16](repeating: 0, count: 0)
  var classOf = [UInt16](repeating: 0, count: 1)
  var offsets = [UInt32](repeating: 0, count: 1)
  var counts = [UInt32](repeating: 0, count: 1)
  var representatives = [UInt16](repeating: 0, count: 1)
  let build = keys.withUnsafeBufferPointer { keyBuffer in
    classOf.withUnsafeMutableBufferPointer { classOfBuffer in
      tiny.withUnsafeMutableBufferPointer { membersBuffer in
        offsets.withUnsafeMutableBufferPointer { offsetsBuffer in
          counts.withUnsafeMutableBufferPointer { countsBuffer in
            representatives.withUnsafeMutableBufferPointer { representativesBuffer in
              buildEnergyPlacementClasses(
                keys: keyBuffer, classOfCPU: classOfBuffer, members: membersBuffer,
                memberOffsets: offsetsBuffer, memberCounts: countsBuffer,
                representativeOfClass: representativesBuffer)
            }
          }
        }
      }
    }
  }
  #expect(build == .malformedStorage)
}
