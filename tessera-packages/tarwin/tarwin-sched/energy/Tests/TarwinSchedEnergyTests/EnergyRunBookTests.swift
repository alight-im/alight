import Foundation
import TarwinSched
import XCTest

@testable import TarwinSchedEnergy

private final class RunBookFixture {
  let memory: UnsafeMutableRawPointer
  let bytes: Int
  let book: SchedulerEnergyRunBook

  init(accountCount: Int = 8, cpuCount: Int = 2) {
    bytes = SchedulerEnergyRunBook.byteCount(accountCount: accountCount, cpuCount: cpuCount)!
    memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    book = SchedulerEnergyRunBook(
      id: 91, memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes),
      accountCount: accountCount, cpuCount: cpuCount)!
  }

  deinit { memory.deallocate() }
}

private final class MachineFixture {
  static let lowHz = UInt64(1_000_000_000)
  static let highHz = UInt64(2_000_000_000)
  static let lowPower = UInt32(500)
  static let highPower = UInt32(1_000)

  let runBookFixture: RunBookFixture
  let points: UnsafeMutablePointer<SchedulerCPUEnergyPoint>
  let ranges: UnsafeMutablePointer<SchedulerCPUEnergyRange>
  let model: SchedulerCPUEnergyAccountingModel

  init() {
    runBookFixture = RunBookFixture()
    points = UnsafeMutablePointer<SchedulerCPUEnergyPoint>.allocate(capacity: 2)
    points[0] = SchedulerCPUEnergyPoint(frequencyHz: Self.lowHz, powerMicrowatts: Self.lowPower)!
    points[1] = SchedulerCPUEnergyPoint(frequencyHz: Self.highHz, powerMicrowatts: Self.highPower)!
    ranges = UnsafeMutablePointer<SchedulerCPUEnergyRange>.allocate(capacity: 2)
    ranges[0] = SchedulerCPUEnergyRange(offset: 0, count: 2)
    ranges[1] = SchedulerCPUEnergyRange(offset: 0, count: 0)
    model = SchedulerCPUEnergyAccountingModel(
      points: UnsafeBufferPointer(start: points, count: 2),
      ranges: UnsafeBufferPointer(start: ranges, count: 2))!
  }

  deinit {
    ranges.deallocate()
    points.deallocate()
  }
}

private struct AccountingEvent: Equatable {
  let name: String
  let executing: UInt64
  let charging: UInt64
}

private final class MachineEvents {
  var accounting: [AccountingEvent] = []
}

private struct RecordingMachine: SchedulerMachine {
  let events: MachineEvents

  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func enterIdle(state: Int?) {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    events.accounting.append(AccountingEvent(name: "end", executing: executing, charging: charging))
  }
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    events.accounting.append(AccountingEvent(name: "begin", executing: executing, charging: charging))
  }
}

private struct TestEnergyBinding: SchedulerEnergyDispatchBinding {
  var now: UInt64 = 0
  var frequency: UInt64
  var accounts: [UInt64: SchedulerEnergyAccount]

  mutating func monotonicNow() -> UInt64 { now }
  mutating func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? { accounts[thread] }
  mutating func frequencyHz(cpu: Int) -> UInt64 { frequency }
}

/// Behavioral tests for exact scheduler-native process CPU-energy accounting.
final class EnergyRunBookTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func energyModel(cpu: Int, hz: UInt64) -> UInt32? {
    guard cpu == 0 else { return nil }
    switch hz {
    case MachineFixture.lowHz: return MachineFixture.lowPower
    case MachineFixture.highHz: return MachineFixture.highPower
    default: return nil
    }
  }

  func testFrequencyTransitionsSplitRuntimeAndEnergyExactly() throws {
    let fixture = RunBookFixture()
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 2, generation: 7))

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 100, to: account, frequencyHz: MachineFixture.lowHz, model: energyModel))
    XCTAssertTrue(fixture.book.frequencyChanged(
      cpu: 0, at: 200, frequencyHz: MachineFixture.highHz, model: energyModel))
    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 300, to: nil, frequencyHz: 0, model: energyModel))

    let delta = try XCTUnwrap(fixture.book.drainAccount(slot: 2))
    XCTAssertEqual(delta.runtimeNs, 200)
    XCTAssertEqual(delta.unmodelledNs, 0)
    XCTAssertEqual(delta.microjoules, 0)
    XCTAssertEqual(delta.femtojoules, 150_000)
    XCTAssertEqual(fixture.book.drainAccount(slot: 2), SchedulerEnergyAccountDelta(
      runtimeNs: 0, unmodelledNs: 0, microjoules: 0, femtojoules: 0))
  }

  func testWholeMicrojoulesAccumulateFromExactFemtojouleFractions() throws {
    let fixture = RunBookFixture()
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 1, generation: 1))

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 0, to: account, frequencyHz: MachineFixture.lowHz, model: energyModel))
    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 1_000_000_000, to: nil, frequencyHz: 0, model: energyModel))

    let delta = try XCTUnwrap(fixture.book.drainAccount(slot: 1))
    XCTAssertEqual(delta.runtimeNs, 1_000_000_000)
    XCTAssertEqual(delta.microjoules, 500)
    XCTAssertEqual(delta.femtojoules, 0)
  }

  func testTwoCPUsAccumulateOneProcessThroughIndependentOwnerSlots() throws {
    let fixture = RunBookFixture()
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 6, generation: 1))
    let model: (Int, UInt64) -> UInt32? = { cpu, hz in
      guard hz == MachineFixture.lowHz else { return nil }
      return cpu == 0 || cpu == 1 ? MachineFixture.lowPower : nil
    }

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 0, to: account, frequencyHz: MachineFixture.lowHz, model: model))
    XCTAssertTrue(fixture.book.switchCPU(
      1, at: 0, to: account, frequencyHz: MachineFixture.lowHz, model: model))
    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 1_000_000_000, to: nil, frequencyHz: 0, model: model))
    XCTAssertTrue(fixture.book.switchCPU(
      1, at: 1_000_000_000, to: nil, frequencyHz: 0, model: model))

    let delta = try XCTUnwrap(fixture.book.drainAccount(slot: 6))
    XCTAssertEqual(delta.runtimeNs, 2_000_000_000)
    XCTAssertEqual(delta.microjoules, 1_000)
    XCTAssertEqual(fixture.book.runningCPUs(slot: 6), 0)
  }

  func testUncertifiedFrequencyIsUnmodelledTimeRatherThanEstimatedEnergy() throws {
    let fixture = RunBookFixture()
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 3, generation: 1))

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 10, to: account, frequencyHz: 1_500_000_000, model: energyModel))
    XCTAssertTrue(fixture.book.settle(cpu: 0, at: 110))

    let delta = try XCTUnwrap(fixture.book.drainAccount(slot: 3))
    XCTAssertEqual(delta.runtimeNs, 100)
    XCTAssertEqual(delta.unmodelledNs, 100)
    XCTAssertEqual(delta.microjoules, 0)
    XCTAssertEqual(delta.femtojoules, 0)
  }

  func testReversedTimeRefusesWithoutMovingTheChargeCursor() throws {
    let fixture = RunBookFixture()
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 5, generation: 1))

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 100, to: account, frequencyHz: MachineFixture.lowHz, model: energyModel))
    XCTAssertFalse(fixture.book.settle(cpu: 0, at: 99))
    XCTAssertTrue(fixture.book.settle(cpu: 0, at: 150))
    let delta = try XCTUnwrap(fixture.book.drainAccount(slot: 5))
    XCTAssertEqual(delta.runtimeNs, 50)
    XCTAssertEqual(delta.unmodelledNs, 0)
  }

  func testGenerationedRetirementRefusesStaleAndRunningAccounts() throws {
    let fixture = RunBookFixture()
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 4, generation: 3))

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 0, to: account, frequencyHz: MachineFixture.lowHz, model: energyModel))
    XCTAssertEqual(fixture.book.boundAccountSlot(cpu: 0), 4)
    XCTAssertFalse(fixture.book.retireAccount(slot: 4))
    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 10, to: nil, frequencyHz: 0, model: energyModel))
    XCTAssertTrue(fixture.book.retireAccount(slot: 4))
    XCTAssertFalse(fixture.book.switchCPU(
      0, at: 20, to: account, frequencyHz: MachineFixture.lowHz, model: energyModel))
  }

  func testMachineUsesDonationSubjectAndExactAcceptedFrequencyEvidence() throws {
    let fixture = MachineFixture()
    let account = try XCTUnwrap(fixture.runBookFixture.book.openAccount(slot: 2, generation: 9))
    let events = MachineEvents()
    var machine = SchedulerEnergyAccountingMachine(
      machine: RecordingMachine(events: events),
      binding: TestEnergyBinding(
        now: 100, frequency: MachineFixture.lowHz, accounts: [44: account]),
      runs: fixture.runBookFixture.book,
      model: fixture.model, cpu: 0)

    machine.beginCPUAccounting(executing: 88, charging: 44)
    machine.binding.now = 200
    machine.frequencyWriteAccepted(cpu: 0, hz: MachineFixture.highHz)
    machine.binding.now = 300
    machine.endCPUAccounting(executing: 88, charging: 44)

    XCTAssertEqual(events.accounting, [
      AccountingEvent(name: "begin", executing: 88, charging: 44),
      AccountingEvent(name: "end", executing: 88, charging: 44),
    ])
    XCTAssertFalse(machine.energyAccountingFailed)
    let delta = try XCTUnwrap(fixture.runBookFixture.book.drainAccount(slot: 2))
    XCTAssertEqual(delta.runtimeNs, 200)
    XCTAssertEqual(delta.unmodelledNs, 0)
    XCTAssertEqual(delta.femtojoules, 150_000)
  }

  func testOpenIntervalProjectionIsExactReadOnlyAndFollowsOnlyBoundCPUs() throws {
    let fixture = RunBookFixture(cpuCount: 4)
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 2, generation: 7))
    let model: (Int, UInt64) -> UInt32? = { cpu, hz in
      guard hz == MachineFixture.lowHz, cpu == 0 || cpu == 1 else { return nil }
      return MachineFixture.lowPower
    }

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 100, to: account, frequencyHz: MachineFixture.lowHz, model: model))
    XCTAssertTrue(fixture.book.switchCPU(
      1, at: 100, to: account, frequencyHz: MachineFixture.lowHz, model: model))

    guard case .exact(let first) = fixture.book.projectOpenIntervals(account, at: 200) else {
      XCTFail("coherent open intervals did not project")
      return
    }
    XCTAssertEqual(first.runtimeNs, 200)
    XCTAssertEqual(first.femtojoules, 100_000)

    // Projection is read-only: asking later projects from the same boundary,
    // not the earlier sample, and commits nothing by itself.
    guard case .exact(let second) = fixture.book.projectOpenIntervals(account, at: 300) else {
      XCTFail("coherent open intervals did not project at the later instant")
      return
    }
    XCTAssertEqual(second.runtimeNs, 400)
    XCTAssertEqual(second.femtojoules, 200_000)
    XCTAssertEqual(fixture.book.drainAccount(slot: 2), SchedulerEnergyAccountDelta(
      runtimeNs: 0, unmodelledNs: 0, microjoules: 0, femtojoules: 0))

    XCTAssertTrue(fixture.book.settle(cpu: 0, at: 300))
    guard case .exact(let afterSettle) = fixture.book.projectOpenIntervals(account, at: 300) else {
      XCTFail("settled inverse CPU evidence did not project")
      return
    }
    XCTAssertEqual(afterSettle.runtimeNs, 200)

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 400, to: nil, frequencyHz: 0, model: model))
    XCTAssertTrue(fixture.book.switchCPU(
      1, at: 400, to: nil, frequencyHz: 0, model: model))
    let committed = try XCTUnwrap(fixture.book.drainAccount(slot: 2))
    XCTAssertEqual(committed.runtimeNs, 600)
    XCTAssertEqual(committed.femtojoules, 300_000)
    guard case .exact(let empty) = fixture.book.projectOpenIntervals(account, at: 400) else {
      XCTFail("an account with no bound CPUs did not project as empty")
      return
    }
    XCTAssertEqual(empty, SchedulerEnergyAccountDelta(
      runtimeNs: 0, unmodelledNs: 0, microjoules: 0, femtojoules: 0))
  }

  func testInverseCPUListSurvivesDirectMigrationBetweenAccounts() throws {
    let fixture = RunBookFixture(cpuCount: 2)
    let first = try XCTUnwrap(fixture.book.openAccount(slot: 2, generation: 1))
    let second = try XCTUnwrap(fixture.book.openAccount(slot: 3, generation: 1))

    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 0, to: first, frequencyHz: MachineFixture.lowHz, model: energyModel))
    XCTAssertTrue(fixture.book.switchCPU(
      1, at: 0, to: first, frequencyHz: MachineFixture.lowHz, model: energyModel))
    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 10, to: second, frequencyHz: MachineFixture.lowHz, model: energyModel))

    guard case .exact(let moved) = fixture.book.projectOpenIntervals(second, at: 20) else {
      XCTFail("the migration destination did not project its one CPU")
      return
    }
    XCTAssertEqual(moved.runtimeNs, 10)
    guard case .exact(let remaining) = fixture.book.projectOpenIntervals(first, at: 20) else {
      XCTFail("the migration source did not project its remaining CPU")
      return
    }
    XCTAssertEqual(remaining.runtimeNs, 20)
    XCTAssertEqual(fixture.book.runningCPUs(slot: 2), 1)
    XCTAssertEqual(fixture.book.runningCPUs(slot: 3), 1)

    XCTAssertTrue(fixture.book.switchCPU(
      1, at: 20, to: nil, frequencyHz: 0, model: energyModel))
    guard case .exact(let empty) = fixture.book.projectOpenIntervals(first, at: 20) else {
      XCTFail("the emptied source account did not project")
      return
    }
    XCTAssertEqual(empty.runtimeNs, 0)
  }

  func testFreshnessIncludesCPUBoundarySlots() {
    let fixture = RunBookFixture()
    XCTAssertTrue(fixture.book.isFresh)
    XCTAssertTrue(fixture.book.settle(cpu: 0, at: 1))
    XCTAssertFalse(fixture.book.isFresh,
      "a CPU boundary cursor is accounting history even before any process is bound")
  }

  func testProjectionRefusesReversedEvidenceAndReopeningUndrainedHistory() throws {
    let fixture = RunBookFixture()
    let account = try XCTUnwrap(fixture.book.openAccount(slot: 1, generation: 3))
    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 100, to: account, frequencyHz: MachineFixture.lowHz, model: energyModel))

    XCTAssertEqual(fixture.book.projectOpenIntervals(account, at: 99), .unavailable)
    XCTAssertTrue(fixture.book.switchCPU(
      0, at: 200, to: nil, frequencyHz: 0, model: energyModel))
    XCTAssertTrue(fixture.book.retireAccount(slot: 1))
    XCTAssertNil(fixture.book.openAccount(slot: 1, generation: 4),
      "a retired account with undrained energy must not be recycled")
    _ = try XCTUnwrap(fixture.book.drainAccount(slot: 1))
    XCTAssertNotNil(fixture.book.openAccount(slot: 1, generation: 4))
  }

  /// Settling the final CPU must remain an indexed owner-slot update. It
  /// must not scan the machine's CPU slots or account table.
  private func measureSettle(cpuCount: Int) -> Double {
    let fixture = RunBookFixture(accountCount: 2, cpuCount: cpuCount)
    let account = fixture.book.openAccount(slot: 1, generation: 1)!
    let cpu = cpuCount - 1
    XCTAssertTrue(fixture.book.switchCPU(
      cpu, at: 0, to: account, frequencyHz: MachineFixture.lowHz, model: energyModel))
    var now = UInt64(0)
    var sink = false
    let batches = 8
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        now &+= 1
        sink = fixture.book.settle(cpu: cpu, at: now)
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertTrue(sink)
    print("cpus \(cpuCount): energy settle \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testSettleCostIsIndependentOfMachineCPUCount() {
    let few = measureSettle(cpuCount: 16)
    let many = measureSettle(cpuCount: 4_096)
    // Both operations index one owner slot and update one account cell. Cache
    // effects may add a bounded constant; a machine-wide scan would not.
    XCTAssertLessThan(many, few * 4 + 1000)
  }

  func testWrongAcceptedFrequencyCPUFailsAccountingClosed() throws {
    let fixture = MachineFixture()
    let account = try XCTUnwrap(fixture.runBookFixture.book.openAccount(slot: 2, generation: 9))
    var machine = SchedulerEnergyAccountingMachine(
      machine: RecordingMachine(events: MachineEvents()),
      binding: TestEnergyBinding(
        now: 100, frequency: MachineFixture.lowHz, accounts: [44: account]),
      runs: fixture.runBookFixture.book,
      model: fixture.model, cpu: 0)

    machine.beginCPUAccounting(executing: 44, charging: 44)
    machine.binding.now = 200
    machine.frequencyWriteAccepted(cpu: 1, hz: MachineFixture.highHz)
    XCTAssertTrue(machine.energyAccountingFailed)
  }
}
