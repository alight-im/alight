import TarwinPower
import XCTest

final class PowerStateTests: XCTestCase {
  private func policy(budget: UInt64 = 50, spurious: UInt32 = 3) -> StandbyPolicy {
    StandbyPolicy(maintenanceBudget: budget, spuriousLimit: spurious)!
  }

  func testSuspendToIdleReturnsToRunningForEveryExit() {
    let exits: [SleepExit] = [
      .wake(.interrupt), .wake(.timer), .wake(.networkPattern), .wake(.policyChange),
      .armingFailed, .deviceRefused, .platformRefused, .platformReturned,
    ]
    for exit in exits {
      var machine = SystemPowerStateMachine(bootNow: 0, standby: policy())
      let entered = machine.beginSleep(.suspendToIdle, at: 10)
      XCTAssertEqual(entered?.from, .running)
      XCTAssertEqual(entered?.to, .suspendToIdle)
      XCTAssertEqual(machine.state, .suspendToIdle)
      let finished = machine.finishSleep(exit, at: 30)
      XCTAssertEqual(finished?.followUp, .resumed)
      XCTAssertEqual(finished?.event.to, .running)
      XCTAssertEqual(machine.state, .running)
    }
  }

  func testOnlySpecifiedTransitionsAreAccepted() {
    var machine = SystemPowerStateMachine(bootNow: 100, standby: policy())
    // Nothing to finish while running, and time may not move backwards.
    XCTAssertNil(machine.finishSleep(.wake(.timer), at: 110))
    XCTAssertNil(machine.beginSleep(.suspendToIdle, at: 99))
    XCTAssertNil(machine.leaveStandby(cause: .request, at: 110))
    XCTAssertNotNil(machine.beginSleep(.suspendToIdle, at: 110))
    // A sleeping system neither sleeps again nor powers off without resuming.
    XCTAssertNil(machine.beginSleep(.suspendToIdle, at: 120))
    XCTAssertNil(machine.beginSleep(.connectedStandby, at: 120))
    XCTAssertNil(machine.powerOff(at: 120))
    XCTAssertEqual(machine.state, .suspendToIdle)
    XCTAssertNotNil(machine.finishSleep(.wake(.interrupt), at: 130))
    // A finished cycle cannot be finished twice.
    XCTAssertNil(machine.finishSleep(.wake(.interrupt), at: 131))
    let off = machine.powerOff(at: 140)
    XCTAssertEqual(off?.to, .off)
    // Off is terminal.
    XCTAssertNil(machine.beginSleep(.suspendToIdle, at: 150))
    XCTAssertNil(machine.powerOff(at: 150))
    XCTAssertEqual(machine.state, .off)
  }

  func testShutdownCanLeaveConnectedStandbyDuringMaintenance() {
    var machine = SystemPowerStateMachine(bootNow: 0, standby: policy())
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 10))
    XCTAssertNotNil(machine.finishSleep(.wake(.timer), at: 20))
    XCTAssertEqual(machine.phase, .maintenance)

    let off = machine.powerOff(at: 30)
    XCTAssertEqual(off?.from, .connectedStandby)
    XCTAssertEqual(off?.to, .off)
    XCTAssertEqual(machine.state, .off)
    XCTAssertEqual(machine.phase, .none)
  }

  func testConnectedStandbyIsRefusedWithoutPlatformPolicy() {
    var machine = SystemPowerStateMachine(bootNow: 0)
    XCTAssertNil(machine.beginSleep(.connectedStandby, at: 1))
    XCTAssertEqual(machine.state, .running)
    XCTAssertNotNil(machine.beginSleep(.suspendToIdle, at: 1))
    XCTAssertNil(StandbyPolicy(maintenanceBudget: 0, spuriousLimit: 1))
    XCTAssertNil(StandbyPolicy(maintenanceBudget: 1, spuriousLimit: 0))
  }

  func testStandbyContinuesAcrossMaintenanceWakesAndEndsOnUserWake() {
    var machine = SystemPowerStateMachine(bootNow: 0, standby: policy(budget: 50))
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 100))
    XCTAssertEqual(machine.phase, .idle)

    // A maintenance timer keeps the state and opens a bounded interval.
    let timer = machine.finishSleep(.wake(.timer), at: 1_000)
    XCTAssertEqual(timer?.followUp, .maintain(until: 1_050))
    XCTAssertEqual(timer?.event.from, .connectedStandby)
    XCTAssertEqual(timer?.event.to, .connectedStandby)
    XCTAssertEqual(machine.state, .connectedStandby)
    XCTAssertEqual(machine.phase, .maintenance)
    XCTAssertFalse(machine.maintenanceOverdue(at: 1_049))
    XCTAssertTrue(machine.maintenanceOverdue(at: 1_050))
    // Suspend-to-idle is not a way back into standby's deep idle.
    XCTAssertNil(machine.beginSleep(.suspendToIdle, at: 1_020))

    let reentered = machine.beginSleep(.connectedStandby, at: 1_020)
    XCTAssertEqual(reentered?.cause, .maintenanceDone)
    XCTAssertEqual(machine.phase, .idle)
    XCTAssertFalse(machine.maintenanceOverdue(at: 5_000))

    // A network push is maintenance too.
    let push = machine.finishSleep(.wake(.networkPattern), at: 2_000)
    XCTAssertEqual(push?.followUp, .maintain(until: 2_050))
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 2_010))

    // A device interrupt ends standby.
    let user = machine.finishSleep(.wake(.interrupt), at: 3_000)
    XCTAssertEqual(user?.followUp, .resumed)
    XCTAssertEqual(machine.state, .running)
    XCTAssertEqual(machine.phase, .none)

    let residency = machine.residency(at: 3_500)
    XCTAssertEqual(residency?.running, 100 + 500)
    XCTAssertEqual(residency?.standbyIdle, 900 + 980 + 990)
    XCTAssertEqual(residency?.standbyMaintenance, 20 + 10)
    XCTAssertEqual(residency?.suspendToIdle, 0)
    XCTAssertEqual(residency?.sleepEntries, 3)
    XCTAssertEqual(residency?.wakes, 3)
    XCTAssertEqual(residency?.maintenanceWakes, 2)
    XCTAssertNil(machine.residency(at: 2_999))
  }

  func testUserInputDuringMaintenanceLeavesStandby() {
    var machine = SystemPowerStateMachine(bootNow: 0, standby: policy())
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 1))
    // Deep idle cannot be left by declaration; only a finished cycle ends it.
    XCTAssertNil(machine.leaveStandby(cause: .wakeInterrupt, at: 2))
    XCTAssertNotNil(machine.finishSleep(.wake(.timer), at: 10))
    XCTAssertNil(machine.leaveStandby(cause: .wakeTimer, at: 11))
    let left = machine.leaveStandby(cause: .wakeInterrupt, at: 12)
    XCTAssertEqual(left?.to, .running)
    XCTAssertEqual(machine.state, .running)
  }

  func testRefusalsResumeAndSpuriousReturnsAreBounded() {
    var machine = SystemPowerStateMachine(bootNow: 0, standby: policy(spurious: 3))
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 1))
    let refused = machine.finishSleep(.deviceRefused, at: 2)
    XCTAssertEqual(refused?.followUp, .resumed)
    XCTAssertEqual(refused?.event.cause, .refused)

    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 3))
    XCTAssertEqual(machine.finishSleep(.platformReturned, at: 4)?.followUp, .reenter)
    XCTAssertTrue(machine.maintenanceOverdue(at: 4))
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 4))
    XCTAssertEqual(machine.finishSleep(.platformReturned, at: 5)?.followUp, .reenter)
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 5))
    // The third consecutive return without a cause gives up.
    XCTAssertEqual(machine.finishSleep(.platformReturned, at: 6)?.followUp, .resumed)
    XCTAssertEqual(machine.state, .running)

    // A validated wake in between resets the count.
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 7))
    XCTAssertEqual(machine.finishSleep(.platformReturned, at: 8)?.followUp, .reenter)
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 8))
    XCTAssertEqual(machine.finishSleep(.platformReturned, at: 9)?.followUp, .reenter)
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 9))
    XCTAssertEqual(machine.finishSleep(.wake(.timer), at: 10)?.followUp, .maintain(until: 60))
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 11))
    XCTAssertEqual(machine.finishSleep(.platformReturned, at: 12)?.followUp, .reenter)
    let residency = machine.residency(at: 12)
    XCTAssertEqual(residency?.refusals, 1)
    XCTAssertEqual(residency?.spuriousReturns, 6)
  }

  func testMaintenanceDeadlineSaturatesAtTheEndOfBootTime() {
    var machine = SystemPowerStateMachine(bootNow: 0, standby: policy(budget: 100))
    XCTAssertNotNil(machine.beginSleep(.connectedStandby, at: 1))
    let late = machine.finishSleep(.wake(.timer), at: UInt64.max - 10)
    XCTAssertEqual(late?.followUp, .maintain(until: UInt64.max))
  }

  func testTraceWordsRoundTripEveryEvent() {
    var machine = SystemPowerStateMachine(bootNow: 0, standby: policy())
    var events: [PowerStateEvent] = []
    events.append(machine.beginSleep(.connectedStandby, at: 1)!)
    events.append(machine.finishSleep(.wake(.networkPattern), at: 2)!.event)
    events.append(machine.beginSleep(.connectedStandby, at: 3)!)
    events.append(machine.finishSleep(.wake(.policyChange), at: 4)!.event)
    events.append(machine.beginSleep(.suspendToIdle, at: 5)!)
    events.append(machine.finishSleep(.platformRefused, at: 6)!.event)
    events.append(machine.powerOff(at: 7)!)
    for event in events {
      XCTAssertEqual(PowerStateEvent(boot: event.boot, traceValue: event.traceValue), event)
      XCTAssertEqual(event.traceSubject, 0)
    }
    // Two different changes never share a trace value.
    XCTAssertEqual(Set(events.map(\.traceValue)).count, events.count)
    XCTAssertNil(PowerStateEvent(boot: 0, traceValue: 0))
    XCTAssertNil(PowerStateEvent(boot: 0, traceValue: events[0].traceValue | 1 << 60))
    XCTAssertNil(PowerStateEvent(boot: 0, traceValue: events[0].traceValue | 1 << 12))
  }
}
