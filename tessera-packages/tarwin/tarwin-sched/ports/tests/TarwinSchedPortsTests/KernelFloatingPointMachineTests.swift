import TarwinSched
import TarwinSchedPorts
import XCTest

/// Behavioral host model of one architecture bracket lane. The production
/// lanes execute privileged register copies only in their target builds;
/// this model proves the port's composition and forwarding contract.
private final class BracketModel: SchedulerKernelFloatingPointBracket {
  enum Event: Equatable {
    case enter(Int)
    case leave(Int)
  }

  let kernelFloatingPointFrames: Int
  var events: [Event] = []
  var refuseEnter = false
  var refuseLeave = false

  init(frames: Int) { kernelFloatingPointFrames = frames }

  func enterKernelBracket(depth: Int) -> Bool {
    events.append(.enter(depth))
    return !refuseEnter && depth >= 0 && depth < kernelFloatingPointFrames
  }

  func leaveKernelBracket(depth: Int) -> Bool {
    events.append(.leave(depth))
    return !refuseLeave && depth >= 0 && depth < kernelFloatingPointFrames
  }
}

private final class MachineModel: SchedulerMachine {
  enum Event: Equatable {
    case save(UInt64)
    case restore(UInt64)
    case saveFP(UInt64, Int)
    case restoreFP(UInt64, Int)
    case idle
    case idleState(Int?)
    case endAccounting(UInt64, UInt64)
    case beginAccounting(UInt64, UInt64)
    case saveVectors(UInt64, UInt8)
    case restoreVectors(UInt64, UInt8)
    case enableVector(ExtendedVectorUnit, UInt64, UInt8)
    case releaseVectors(UInt64)
    case schedulerEvent
    case schedulerMeasure
    case settleEnergy
    case frequencyChanged
  }

  var events: [Event] = []
  var vectorEnabled = true

  func save(thread: UInt64) { events.append(.save(thread)) }
  func restore(thread: UInt64) { events.append(.restore(thread)) }
  func saveUserFPForKernel(thread: UInt64, depth: Int) { events.append(.saveFP(thread, depth)) }
  func restoreUserFPForKernel(thread: UInt64, depth: Int) { events.append(.restoreFP(thread, depth)) }
  func enterIdle() { events.append(.idle) }
  func enterIdle(state: Int?) { events.append(.idleState(state)) }
  func endCPUAccounting(executing: UInt64, charging: UInt64) {
    events.append(.endAccounting(executing, charging))
  }
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    events.append(.beginAccounting(executing, charging))
  }
  func saveExtendedVectors(thread: UInt64, mask: UInt8) { events.append(.saveVectors(thread, mask)) }
  func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    events.append(.restoreVectors(thread, mask))
  }
  func enableExtendedVector(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool {
    events.append(.enableVector(unit, thread, mask))
    return vectorEnabled
  }
  func releaseExtendedVectors(thread: UInt64) { events.append(.releaseVectors(thread)) }
  func schedulerEvent(_ event: SchedulerEvent) { events.append(.schedulerEvent) }
  func schedulerMeasure(_ measure: SchedulerMeasure) { events.append(.schedulerMeasure) }
  func settleEnergy() { events.append(.settleEnergy) }
  func frequencyChanged() { events.append(.frequencyChanged) }
}

final class KernelFloatingPointMachineTests: XCTestCase {
  private typealias Machine = KernelFloatingPointMachine<MachineModel, BracketModel>

  private func composes(frames: Int) -> Bool {
    if Machine(machine: MachineModel(), bracket: BracketModel(frames: frames)) == nil {
      return false
    }
    return true
  }

  @discardableResult
  private func withMachine<Result>(
    frames: Int = 8,
    _ body: (inout Machine, MachineModel, BracketModel) -> Result
  ) -> Result {
    let inner = MachineModel()
    let bracket = BracketModel(frames: frames)
    guard var machine = Machine(machine: inner, bracket: bracket) else {
      fatalError("a full-depth host model must compose")
    }
    return body(&machine, inner, bracket)
  }

  func testCompositionRequiresTheSchedulersWholeNestingDepth() {
    XCTAssertFalse(composes(frames: 0))
    XCTAssertFalse(composes(frames: 7))
    XCTAssertTrue(composes(frames: 8))
    XCTAssertTrue(composes(frames: 9))
  }

  func testKernelBracketCallsGoToTheArchitectureLaneAtTheExactDepth() {
    withMachine { machine, inner, bracket in
      machine.saveUserFPForKernel(thread: 41, depth: 3)
      machine.restoreUserFPForKernel(thread: 41, depth: 3)

      XCTAssertEqual(bracket.events, [.enter(3), .leave(3)])
      XCTAssertEqual(inner.events, [])
      XCTAssertFalse(machine.bracketRefused)
    }
  }

  func testEveryOrdinaryMachineOperationForwardsWithoutReordering() {
    withMachine { machine, inner, bracket in
      machine.save(thread: 2)
      machine.restore(thread: 3)
      machine.enterIdle()
      machine.enterIdle(state: 4)
      machine.endCPUAccounting(executing: 5, charging: 6)
      machine.beginCPUAccounting(executing: 7, charging: 8)
      machine.saveExtendedVectors(thread: 9, mask: 1)
      machine.restoreExtendedVectors(thread: 10, mask: 2)
      XCTAssertTrue(machine.enableExtendedVector(.sve, thread: 11, mask: 3))
      machine.releaseExtendedVectors(thread: 12)
      machine.schedulerEvent(.wakeUp(cpu: 1, thread: 13, at: 14))
      machine.schedulerMeasure(.wakeToRunning(cpu: 1, thread: 13, qos: 4, wokenAt: 14, selectedAt: 15))
      machine.settleEnergy()
      machine.frequencyChanged()

      XCTAssertEqual(inner.events, [
        .save(2), .restore(3), .idle, .idleState(4),
        .endAccounting(5, 6), .beginAccounting(7, 8),
        .saveVectors(9, 1), .restoreVectors(10, 2),
        .enableVector(.sve, 11, 3), .releaseVectors(12),
        .schedulerEvent, .schedulerMeasure, .settleEnergy, .frequencyChanged,
      ])
      XCTAssertEqual(bracket.events, [])
      XCTAssertFalse(machine.bracketRefused)
    }
  }

  func testARefusedArchitectureCopyIsLatchedAsCompositionEvidence() {
    withMachine { machine, _, bracket in
      bracket.refuseEnter = true
      machine.saveUserFPForKernel(thread: 1, depth: 0)
      XCTAssertTrue(machine.bracketRefused)

      bracket.refuseEnter = false
      machine.saveUserFPForKernel(thread: 1, depth: 0)
      XCTAssertTrue(machine.bracketRefused)

      bracket.refuseLeave = true
      machine.restoreUserFPForKernel(thread: 1, depth: 0)
      XCTAssertTrue(machine.bracketRefused)
    }
  }

  @discardableResult
  private func withHeart<Result>(
    _ body: (inout SchedulerHeart<Machine>, MachineModel, BracketModel) -> Result
  ) -> Result {
    let inner = MachineModel()
    let bracket = BracketModel(frames: 8)
    guard let machine = Machine(machine: inner, bracket: bracket) else {
      fatalError("a full-depth host model must compose")
    }
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    return body(&heart, inner, bracket)
  }

  func testSchedulerHeartBracketsNestThroughTheComposedPort() {
    withHeart { heart, _, bracket in
      XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
      XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

      XCTAssertTrue(heart.enterKernelFloatingPoint())
      XCTAssertTrue(heart.enterKernelFloatingPoint())
      XCTAssertEqual(heart.kernelFloatingPointDepth, 2)
      XCTAssertEqual(bracket.events, [.enter(0), .enter(1)])

      XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 1), .nested(depth: 1))
      XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 2), .completed(.unchanged(thread: 1)))
      XCTAssertEqual(bracket.events, [.enter(0), .enter(1), .leave(1), .leave(0)])
      XCTAssertEqual(heart.kernelFloatingPointDepth, 0)
      XCTAssertFalse(heart.machine.bracketRefused)
    }
  }
}
