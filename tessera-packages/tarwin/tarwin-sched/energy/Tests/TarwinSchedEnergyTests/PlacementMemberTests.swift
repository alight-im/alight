import TarwinSched
import Testing

@testable import TarwinSchedEnergy

// Behavioral tests for the inverse member layout and the bounded, board-indexed
// member pick used on large machines.

private final class MemberMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  func schedulerEvent(_ event: SchedulerEvent) {}
}

private func memberOffer(
  online: Bool = true, load: UInt32, idle: Bool = true,
  efficiency: Bool = true, thermalHeadroom: Bool = true
) -> CpuOffer {
  CpuOffer(
    online: online, features: 0xff, capacity: 500_000_000, energy: 40, load: load,
    efficiency: efficiency, idle: idle, thermalHeadroom: thermalHeadroom,
    runningSiblingJob: 0, isolatedSiblings: false)
}

private final class MemberBoardFixture {
  let cpuCount: Int
  let cells: UnsafeMutableBufferPointer<SchedulerPlacementCell>
  let board: SchedulerPlacementBoard
  let hearts: UnsafeMutablePointer<SchedulerHeart<MemberMachine>>

  init?(cpuCount: Int) {
    self.cpuCount = cpuCount
    guard let cellCount = SchedulerPlacementBoard.cellCount(cpus: cpuCount) else { return nil }
    cells = .allocate(capacity: cellCount)
    guard let board = SchedulerPlacementBoard(storage: cells, cpus: cpuCount) else {
      cells.deallocate()
      return nil
    }
    self.board = board
    hearts = .allocate(capacity: cpuCount)
    for cpu in 0..<cpuCount {
      hearts.advanced(by: cpu).initialize(
        to: SchedulerHeart(now: 0, identity: UInt64(cpu + 1), machine: MemberMachine()))
    }
  }

  deinit {
    for cpu in 0..<cpuCount { hearts.advanced(by: cpu).deinitialize(count: 1) }
    hearts.deallocate()
    cells.deallocate()
  }

  func attach(_ cpu: Int, slot: Int) {
    hearts.advanced(by: cpu).pointee.attachPlacementBoard(board, slot: slot)
  }

  func run(_ cpu: Int) -> Bool {
    let heart = hearts.advanced(by: cpu)
    let id = UInt64(cpu + 1) * 17
    return heart.pointee.create(id: id, qos: SchedClass.normal)
      && heart.pointee.wake(id, now: 0) == .leftIdle(to: id)
  }
}

@Test func slotMapIsTheInverseOfTheGroupedMemberOrder() {
  var members: [UInt16] = [2, 0, 1]
  var slots = [UInt16](repeating: 0, count: 3)
  let built = members.withUnsafeBufferPointer { memberBuffer in
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      buildEnergyPlacementSlotMap(members: memberBuffer, cpuCount: 3, into: slotBuffer)
    }
  }
  #expect(built)
  #expect(slots == [1, 2, 0])
}

@Test func slotMapRefusesADuplicateMember() {
  var members: [UInt16] = [1, 1, 2]
  var slots = [UInt16](repeating: 0, count: 3)
  let built = members.withUnsafeBufferPointer { memberBuffer in
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      buildEnergyPlacementSlotMap(members: memberBuffer, cpuCount: 3, into: slotBuffer)
    }
  }
  #expect(!built)
}

@Test func boardMemberPickUsesTheFirstUnloadedEligibleMember() throws {
  let fixture = try #require(MemberBoardFixture(cpuCount: 2))
  fixture.attach(0, slot: 0)
  fixture.attach(1, slot: 1)
  #expect(fixture.run(0))
  var members: [UInt16] = [0, 1]
  var offers = [memberOffer(load: 1, idle: false), memberOffer(load: 0)]
  let selection = members.withUnsafeBufferPointer { memberBuffer in
    offers.withUnsafeBufferPointer { offerBuffer in
      selectEnergyClassMemberOnBoard(
        memberCPUs: memberBuffer, boardSlotStart: 0, board: fixture.board,
        offers: offerBuffer, requiredFeatures: 0, job: 9, qos: SchedClass.normal,
        demandPpb: 100_000_000, haveEfficiencyCores: true,
        unloadedProbeLimit: 4, loadedSampleLimit: 2, probeSalt: 17)
    }
  }
  #expect(selection == .selected(cpu: 1, unloaded: true))
}

@Test func boardMemberPickComparesOnlyABoundedSampleWhenNoMemberIsUnloaded() throws {
  let fixture = try #require(MemberBoardFixture(cpuCount: 3))
  for cpu in 0..<3 {
    fixture.attach(cpu, slot: cpu)
    #expect(fixture.run(cpu))
  }
  var members: [UInt16] = [0, 1, 2]
  var offers = [memberOffer(load: 7, idle: false), memberOffer(load: 2, idle: false),
                memberOffer(load: 5, idle: false)]
  let selection = members.withUnsafeBufferPointer { memberBuffer in
    offers.withUnsafeBufferPointer { offerBuffer in
      selectEnergyClassMemberOnBoard(
        memberCPUs: memberBuffer, boardSlotStart: 0, board: fixture.board,
        offers: offerBuffer, requiredFeatures: 0, job: 9, qos: SchedClass.normal,
        demandPpb: 100_000_000, haveEfficiencyCores: true,
        unloadedProbeLimit: 2, loadedSampleLimit: 3, probeSalt: 0)
    }
  }
  #expect(selection == .selected(cpu: 1, unloaded: false))
}

@Test func boardMemberPickRefusesAMalformedLayout() throws {
  let fixture = try #require(MemberBoardFixture(cpuCount: 2))
  var members: [UInt16] = [0, 1]
  var offers = [memberOffer(load: 0), memberOffer(load: 0)]
  let selection = members.withUnsafeBufferPointer { memberBuffer in
    offers.withUnsafeBufferPointer { offerBuffer in
      selectEnergyClassMemberOnBoard(
        memberCPUs: memberBuffer, boardSlotStart: 1, board: fixture.board,
        offers: offerBuffer, requiredFeatures: 0, job: 9, qos: SchedClass.normal,
        demandPpb: 100_000_000, haveEfficiencyCores: true,
        unloadedProbeLimit: 1, loadedSampleLimit: 1, probeSalt: 0)
    }
  }
  #expect(selection == .invalidConfiguration)
}

@Test func classMemberSliceIsExactlyTheClassRange() {
  var members: [UInt16] = [2, 0, 1, 3]
  var offsets: [UInt32] = [0, 1]
  var counts: [UInt32] = [1, 3]
  let slice = members.withUnsafeBufferPointer { memberBuffer in
    offsets.withUnsafeBufferPointer { offsetBuffer in
      counts.withUnsafeBufferPointer { countBuffer in
        energyPlacementClassMembers(
          class: 1, members: memberBuffer, memberOffsets: offsetBuffer,
          memberCounts: countBuffer, classCount: 2)
      }
    }
  }
  guard let slice else { Issue.record("the class range must rebind"); return }
  #expect(slice.count == 3)
  #expect(slice[0] == 0)
  #expect(slice[1] == 1)
  #expect(slice[2] == 3)
}
