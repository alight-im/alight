import TarwinSched
import XCTest

final class SMPMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  var recorded: [SchedulerEvent] = []
  func schedulerEvent(_ event: SchedulerEvent) { recorded.append(event) }
}

/// Pinned cells for one placement board, freed with the owner.
final class PlacementBoardStorage {
  let board: SchedulerPlacementBoard
  private let cells: UnsafeMutableBufferPointer<SchedulerPlacementCell>

  init(cpus: Int) {
    cells = .allocate(capacity: SchedulerPlacementBoard.cellCount(cpus: cpus)!)
    board = SchedulerPlacementBoard(storage: cells, cpus: cpus)!
  }

  deinit { cells.deallocate() }
}

struct SMPTopology {
  var cluster: UInt32
  var features: UInt64
  var capacity: UInt32
  var energy: UInt32
  var efficiency: Bool
  var isolatedSiblings: Bool
  var energyPlacementClass: UInt16

  // Keep the long-standing test initializer small: complex scale-test map
  // closures were already near the type checker's expression limit before
  // exact energy classes existed. Tests that need distinct classes assign
  // this property after construction.
  init(
    cluster: UInt32, features: UInt64 = .max, capacity: UInt32 = 1_000,
    energy: UInt32, efficiency: Bool = false, isolatedSiblings: Bool = false
  ) {
    self.cluster = cluster
    self.features = features
    self.capacity = capacity
    self.energy = energy
    self.efficiency = efficiency
    self.isolatedSiblings = isolatedSiblings
    self.energyPlacementClass = 0
  }
}

struct SMPFixtureResidency: SchedulerWorkIntervalResidency {
  let fixture: SMPFixture

  func residentCPU(of thread: UInt64) -> Int? { fixture.residentIfAny(of: thread) }
}

final class SMPFixture {
  let count: Int
  let hearts: UnsafeMutablePointer<SchedulerHeart<SMPMachine>>
  let references: UnsafeMutableBufferPointer<SchedulerCPUReference<SMPMachine>>
  let placement: PlacementBoardStorage

  init(_ topology: [SMPTopology]) {
    count = topology.count
    placement = PlacementBoardStorage(cpus: topology.count)
    hearts = UnsafeMutablePointer<SchedulerHeart<SMPMachine>>.allocate(capacity: topology.count)
    let referenceMemory = UnsafeMutablePointer<SchedulerCPUReference<SMPMachine>>.allocate(
      capacity: topology.count)
    references = UnsafeMutableBufferPointer(start: referenceMemory, count: topology.count)
    for i in topology.indices {
      hearts.advanced(by: i).initialize(
        to: SchedulerHeart(now: 0, identity: UInt64(i + 1), machine: SMPMachine()))
      referenceMemory.advanced(by: i).initialize(
        to: SchedulerCPUReference(
          heart: hearts.advanced(by: i), cluster: topology[i].cluster,
          features: topology[i].features, capacity: topology[i].capacity,
          energy: topology[i].energy, efficiency: topology[i].efficiency,
          isolatedSiblings: topology[i].isolatedSiblings,
          energyPlacementClass: topology[i].energyPlacementClass))
    }
  }

  deinit {
    for i in 0..<count {
      hearts.advanced(by: i).deinitialize(count: 1)
      references.baseAddress?.advanced(by: i).deinitialize(count: 1)
    }
    hearts.deallocate()
    references.baseAddress?.deallocate()
  }

  func heart(_ cpu: Int) -> UnsafeMutablePointer<SchedulerHeart<SMPMachine>> {
    hearts.advanced(by: cpu)
  }

  func withCoordinator<Result>(
    _ body: (borrowing SchedulerSMPCoordinator<SMPMachine>) throws -> Result
  ) rethrows -> Result {
    let immutable = UnsafeBufferPointer(rebasing: references[..<count])
    guard let coordinator = SchedulerSMPCoordinator(cpus: immutable, board: placement.board) else {
      preconditionFailure("fixture references failed SMP coordinator validation")
    }
    return try body(coordinator)
  }

  /// The CPU whose queue holds `thread`, as the thread's owner would have
  /// recorded it; CPU 0 for a thread that is nowhere.
  /// The CPU whose queue holds `thread`, as its owner would have recorded.
  func residentIfAny(of thread: UInt64) -> Int? {
    (0..<count).first { hearts[$0].residence(of: thread) != .absent }
  }

  func resident(of thread: UInt64) -> Int {
    (0..<count).first { heart($0).pointee.residence(of: thread) != .absent } ?? 0
  }

  func environments() -> [SchedulerCPUEnvironment] {
    (0..<count).map { _ in
      SchedulerCPUEnvironment(online: true, thermalHeadroom: true, runningSiblingJob: 0)
    }
  }
}


func emptyOffer() -> CpuOffer {
  CpuOffer(
    online: false, features: 0, capacity: 0, energy: 0, load: 0,
    efficiency: false, idle: false, thermalHeadroom: false,
    runningSiblingJob: 0, isolatedSiblings: false)
}
