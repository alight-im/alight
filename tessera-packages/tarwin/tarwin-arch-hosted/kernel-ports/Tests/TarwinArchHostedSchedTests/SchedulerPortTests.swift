import TarwinArchHostedMachine
import TarwinSched
import XCTest

@testable import TarwinArchHostedSched

private func pattern(_ seed: UInt64) -> HostedFloatingPointState {
  var state = HostedFloatingPointState()
  for register in 0..<HostedFloatingPointState.registerCount {
    state[register] = (seed &+ UInt64(register), ~seed &- UInt64(register))
  }
  state.control = seed ^ 0x55
  state.status = seed ^ 0xAA
  return state
}

/// tarwin-sched's own heart over the hosted machine boundary (Tarwin.md
/// sections 11.3, 12.10 and 18): these tests drive the real run queue
/// through the conformances of `TarwinArchHostedSched` and read the machine
/// back, so a divergence between what the scheduler asks and what the
/// machine does is a failure of the seam, not of a scripted recorder.
final class SchedulerPortTests: XCTestCase {
  private func makeMachine() throws -> HostedMachine {
    try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 1_000)))
  }

  func testSwitchesMoveRealFramesAndAccountingReachesTheMachine() throws {
    let machine = try makeMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
    machine.run(cpu: 0) {
      XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
      XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))

      XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
      XCTAssertEqual(machine.loadedThread, 1)
      machine.liveFloatingPoint = pattern(11)
      machine.advanceCounter(by: 100)

      _ = heart.wake(2, now: 1)
      XCTAssertEqual(heart.block(1, now: 2), .switched(from: 1, to: 2))
      XCTAssertEqual(machine.loadedThread, 2)
      XCTAssertEqual(
        machine.savedFloatingPoint(ofThread: 1), pattern(11),
        "the outgoing thread's registers are in its frame")
      XCTAssertEqual(
        machine.liveFloatingPoint, HostedFloatingPointState(),
        "nothing of thread 1 is live in thread 2")
      XCTAssertEqual(
        machine.cpuTicks(ofThread: 1), 100,
        "the accounting run closed with the counter the machine kept")

      machine.liveFloatingPoint = pattern(22)
      machine.advanceCounter(by: 50)
      XCTAssertEqual(heart.block(2, now: 3), .enteredIdle(from: 2))
      XCTAssertTrue(machine.isIdle)
      XCTAssertEqual(machine.cpuTicks(ofThread: 2), 50)
      XCTAssertEqual(
        machine.liveFloatingPoint, HostedFloatingPointState(), "idle sees no user registers")

      machine.advanceCounter(by: 25)
      XCTAssertEqual(heart.wake(1, now: 4), .leftIdle(to: 1))
      XCTAssertEqual(machine.loadedThread, 1)
      XCTAssertEqual(machine.liveFloatingPoint, pattern(11), "thread 1 comes back exactly")
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testKernelFloatingPointBracketsRestoreExactUserState() throws {
    let machine = try makeMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
    machine.run(cpu: 0) {
      XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
      XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
      machine.liveFloatingPoint = pattern(7)

      XCTAssertTrue(heart.enterKernelFloatingPoint())
      machine.liveFloatingPoint = pattern(99)
      XCTAssertTrue(heart.enterKernelFloatingPoint(), "brackets nest")
      machine.liveFloatingPoint = pattern(55)
      XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 1), .nested(depth: 1))
      XCTAssertEqual(machine.liveFloatingPoint, pattern(99), "the inner bracket restores its own entry")
      XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 2), .completed(.unchanged(thread: 1)))
      XCTAssertEqual(machine.liveFloatingPoint, pattern(7), "the user state is exact again")
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testLazyUnitFirstUseTrapsIntoTheHeartAndTheStateTravels() throws {
    let machine = try makeMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
    machine.run(cpu: 0) {
      XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
      XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
      XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

      var trap: SchedulerExtendedVectorTrap?
      var traps = 0
      let used: UInt64? = machine.useExtendedUnit(
        .sve,
        firstUse: { unit, thread in
          traps += 1
          XCTAssertEqual(unit, .sve)
          trap = heart.extendedVectorFirstUse(.sve, thread: thread, now: 1)
        },
        { state in
          state[0] = 42
          return state[0]
        })
      XCTAssertEqual(used, 42)
      XCTAssertEqual(traps, 1)
      XCTAssertEqual(trap, .enabled)
      XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), HostedExtendedUnit.sve.bit)
      XCTAssertEqual(
        heart.extendedVectorFirstUse(.sve, thread: 1, now: 2), .alreadyEnabled,
        "one trap per thread and unit")

      // Switch away and back: the unit's state is the thread's own.
      _ = heart.wake(2, now: 3)
      XCTAssertEqual(heart.block(1, now: 4), .switched(from: 1, to: 2))
      XCTAssertEqual(machine.savedExtendedState(.sve, ofThread: 1)?[0], 42)
      let other = machine.useExtendedUnit(.sve) { state in state[0] }
      XCTAssertEqual(other, 0, "thread 2 starts from the state a first use has")
      machine.useExtendedUnit(.sve) { state in state[0] = 7 }
      XCTAssertEqual(heart.block(2, now: 5), .enteredIdle(from: 2))
      XCTAssertEqual(heart.wake(1, now: 6), .leftIdle(to: 1))
      var trappedAgain = false
      let back: UInt64? = machine.useExtendedUnit(
        .sve,
        firstUse: { _, _ in trappedAgain = true },
        { state in state[0] })
      XCTAssertEqual(back, 42, "the unit comes back as the thread left it")
      XCTAssertFalse(trappedAgain, "a used unit does not trap again")
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testAKernelFloatingPointBracketPutsTheUsersUnitsAside() throws {
    let machine = try makeMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
    machine.run(cpu: 0) {
      XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
      XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
      machine.useExtendedUnit(
        .sve,
        firstUse: { unit, thread in
          if let trapped = ExtendedVectorUnit(rawValue: unit.rawValue) {
            _ = heart.extendedVectorFirstUse(trapped, thread: thread, now: 0)
          }
        },
        { state in state[0] = 42 })

      XCTAssertTrue(heart.enterKernelFloatingPoint())
      machine.useExtendedUnit(.sve) { state in
        XCTAssertEqual(state[0], 0, "inside the bracket the units hold nothing the thread needs")
      }
      XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 1), .completed(.unchanged(thread: 1)))
      let back = machine.useExtendedUnit(.sve) { state in state[0] }
      XCTAssertEqual(back, 42, "the user's unit state is exact again afterwards")
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testATrapThatIsNotTheRunningThreadIsRefusedAndRecordsNothing() throws {
    let machine = try makeMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
    machine.run(cpu: 0) {
      XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
      XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
      // A trap names a thread that is not running on this CPU: the
      // scheduler never asks the machine, and the mask gains nothing.
      XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 2, now: 1), .notRunning)
      // The machine's own primitive states the same misuse precisely.
      XCTAssertFalse(machine.enableExtendedUnit(.sve, forThread: 2))
      XCTAssertEqual(machine.lastFrameFault, .notLoaded)
      let faults = machine.frameFaultCount
      XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), 0)
      XCTAssertEqual(machine.frameFaultCount, faults, "the refusal itself enables nothing")
    }
  }

  func testTheMachineCounterIsTheSchedulersSample() throws {
    let machine = try makeMachine()
    var source = HostedCounterSource(machine: machine)
    machine.run(cpu: 0) {
      let first = source.sample()
      machine.advanceCounter(by: 500)
      let second = source.sample()
      XCTAssertEqual(second &- first, 500)
      XCTAssertGreaterThanOrEqual(second, first, "the counter never goes backwards")
    }
  }
}
