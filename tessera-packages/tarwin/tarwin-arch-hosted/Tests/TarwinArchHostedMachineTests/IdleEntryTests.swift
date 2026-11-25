import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `IdleEntryPort` in tarwin-power, over the port's own
/// entry and stay types, so the port proves the shape without importing it.
protocol IdleEntryPortShape {
  associatedtype Entry
  associatedtype Stay
  func admits(_ entry: Entry) -> Bool
  func enter(_ entry: Entry) -> Stay
}

extension HostedIdleEntryPort: IdleEntryPortShape {}

private let start: UInt64 = 1_000_000

final class IdleEntryTests: XCTestCase {

  private func state(
    _ entry: UInt64, _ wake: UInt64, _ residency: UInt64, timer: Bool = false, context: Bool = false
  ) throws -> HostedIdleState {
    try XCTUnwrap(HostedIdleState(
      entryLatency: entry, wakeLatency: wake, minResidency: residency, localTimerStops: timer,
      losesContext: context))
  }

  /// Two clusters of two CPUs: both have the retention state, each its own
  /// power-down state.
  private func machine() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, lineCount: 1, counter: .manual(start: start)))
    let retention = try state(1_000, 3_000, 10_000, timer: true)
    XCTAssertTrue(machine.installIdleStates(
      [.architectural, retention, try state(10_000, 50_000, 500_000, timer: true, context: true)],
      cpus: 0..<2))
    XCTAssertTrue(machine.installIdleStates(
      [.architectural, retention, try state(20_000, 90_000, 900_000, timer: true, context: true)],
      cpus: 2..<4))
    return machine
  }

  private func waitUntil(_ condition: () -> Bool) {
    while !condition() { usleep(100) }
  }

  private func parameter(_ entry: HostedIdleEntry?) -> UInt32? {
    guard case .firmwareCall(let value) = entry else { return nil }
    return value
  }

  func testAStateIsEnteredTheWayTheFirmwareTablesSay() throws {
    let machine = try machine()
    let tree = try XCTUnwrap(ReadTree(try XCTUnwrap(machine.firmwareTree(
      HostedFirmwareDescription(
        memory: [try XCTUnwrap(HostedFirmwareRange(base: 0x8000_0000, byteCount: 1 << 30))])))))
    let cpus = try XCTUnwrap(tree.node(path: "/cpus")).children.filter { $0.string("device_type") == "cpu" }
    for cpu in 0..<4 {
      XCTAssertEqual(machine.idleEntry(cpu: cpu, index: 0), .architectural)
      let handles = try XCTUnwrap(cpus[cpu].cells("cpu-idle-states"))
      for index in 1..<machine.idleStateCount(cpu: cpu) {
        let node = try XCTUnwrap(tree.handles[handles[index - 1]])
        let stated = try XCTUnwrap(node.cell("arm,psci-suspend-param"))
        XCTAssertEqual(machine.idleEntry(cpu: cpu, index: index), .firmwareCall(stated))
      }
      XCTAssertNil(machine.idleEntry(cpu: cpu, index: 3))
      XCTAssertNil(machine.idleEntry(cpu: cpu, index: -1))
    }
    XCTAssertNil(machine.idleEntry(cpu: 4, index: 0))
    // One state is one power state on every CPU that has it.
    XCTAssertEqual(machine.idleEntry(cpu: 0, index: 1), machine.idleEntry(cpu: 3, index: 1))
    XCTAssertNotEqual(machine.idleEntry(cpu: 0, index: 2), machine.idleEntry(cpu: 3, index: 2))
    XCTAssertNotEqual(machine.idleEntry(cpu: 0, index: 1), machine.idleEntry(cpu: 0, index: 2))
  }

  func testAStateKeepsItsPowerStateWhenTablesAreReplaced() throws {
    let machine = try machine()
    let retention = try XCTUnwrap(machine.idleEntry(cpu: 0, index: 1))
    let deep = try XCTUnwrap(machine.idleEntry(cpu: 2, index: 2))
    // The second cluster's deep state moves to the first, behind a new one.
    XCTAssertTrue(machine.installIdleStates(
      [
        .architectural, try state(500, 800, 2_000),
        try state(20_000, 90_000, 900_000, timer: true, context: true),
        try state(1_000, 3_000, 10_000, timer: true),
      ], cpus: 0..<2))
    XCTAssertEqual(machine.idleEntry(cpu: 0, index: 2), deep)
    XCTAssertEqual(machine.idleEntry(cpu: 0, index: 3), retention)
    let fresh = try XCTUnwrap(machine.idleEntry(cpu: 0, index: 1))
    XCTAssertFalse([retention, deep, machine.idleEntry(cpu: 1, index: 2)].contains(fresh))
    XCTAssertEqual(machine.idleEntry(cpu: 3, index: 2), deep, "the other cluster is untouched")
  }

  func testACPUAdmitsTheWaitAndItsOwnFirmwareStatesOnly() throws {
    let machine = try machine()
    let port = HostedIdleEntryPort(machine: machine)
    let own = try XCTUnwrap(machine.idleEntry(cpu: 0, index: 2))
    let other = try XCTUnwrap(machine.idleEntry(cpu: 2, index: 2))
    XCTAssertFalse(port.admits(.architectural), "the caller executes for no CPU")
    machine.run(cpu: 0) {
      XCTAssertTrue(port.admits(.architectural))
      XCTAssertTrue(port.admits(own))
      XCTAssertTrue(port.admits(machine.idleEntry(cpu: 0, index: 1)!))
      XCTAssertFalse(port.admits(other), "a state of the other cluster")
      XCTAssertFalse(port.admits(.firmwareCall(0)))
      XCTAssertFalse(port.admits(.firmwareCall(0xFFFF_FFFF)))
      XCTAssertFalse(port.admits(.monitorWait(0x20)))
      XCTAssertFalse(port.admits(.portRead(0x414)))
    }
    machine.run(cpu: 3) {
      XCTAssertTrue(port.admits(other))
      XCTAssertFalse(port.admits(own))
    }
  }

  func testAFirmwareCallPutsTheCPUInTheStateItNames() throws {
    let machine = try machine()
    let port = HostedIdleEntryPort(machine: machine)
    let deep = try XCTUnwrap(machine.idleEntry(cpu: 1, index: 2))
    let stays = Recorder<HostedIdleEntryStay>()
    let checks = Recorder<Bool>()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      machine.runUserBranches(target: 0x7000)
      stays.append(port.enter(deep))
      checks.append(machine.interruptsMasked)
      checks.append(machine.inheritedUserBranchTarget == nil)
    })
    waitUntil { machine.currentIdleState(cpu: 1) == 2 }
    machine.advanceCounter(by: 100_000)
    machine.sendReschedule(to: 1)
    machine.advanceCounter(by: 40_000)
    thread.join()
    XCTAssertEqual(stays.values, [.stayed(contextLost: true)])
    XCTAssertEqual(checks.values, [true, true], "masked on return, and powered down in between")
    let residency = try XCTUnwrap(machine.idleResidency(cpu: 1, state: 2))
    XCTAssertEqual(residency.entries, 1)
    XCTAssertEqual(residency.ticks, 140_000)
    XCTAssertEqual(machine.idleContextLossCount(cpu: 1), 1)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 1)?.made, 1)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.made, 0)

    // A state that keeps context says so.
    let retention = try XCTUnwrap(machine.idleEntry(cpu: 0, index: 1))
    let second = try XCTUnwrap(machine.start(cpu: 0) { stays.append(port.enter(retention)) })
    waitUntil { machine.currentIdleState(cpu: 0) == 1 }
    machine.sendReschedule(to: 0)
    machine.advanceCounter(by: 3_000)
    second.join()
    XCTAssertEqual(stays.values.last, .stayed(contextLost: false))
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 1)?.entries, 1)
  }

  func testAPendingWakeIsAnsweredWithoutWaiting() throws {
    let machine = try machine()
    let port = HostedIdleEntryPort(machine: machine)
    machine.run(cpu: 0) {
      machine.sendReschedule(to: 0)
      XCTAssertEqual(port.enter(machine.idleEntry(cpu: 0, index: 2)!), .woken)
      XCTAssertEqual(port.enter(.architectural), .woken)
    }
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 2)?.entries, 0)
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 0)?.entries, 0)
    XCTAssertEqual(machine.idleContextLossCount(cpu: 0), 0)
  }

  func testTheFirmwareRejectsWhatIsNotAStateOfTheCallingCPU() throws {
    let machine = try machine()
    let port = HostedIdleEntryPort(machine: machine)
    let other = try XCTUnwrap(machine.idleEntry(cpu: 2, index: 2))
    let own = try XCTUnwrap(machine.idleEntry(cpu: 0, index: 2))
    XCTAssertEqual(port.enter(.architectural), .refused, "the caller executes for no CPU")
    XCTAssertFalse(machine.setIdleFirmwareRejects(cpu: 0, index: 0, true), "the wait is not the firmware's")
    XCTAssertFalse(machine.setIdleFirmwareRejects(cpu: 0, index: 3, true))
    XCTAssertFalse(machine.setIdleFirmwareRejects(cpu: 4, index: 1, true))
    XCTAssertTrue(machine.setIdleFirmwareRejects(cpu: 0, index: 2, true))
    machine.run(cpu: 0) {
      // Nothing is pending: a call that entered a state would not return.
      XCTAssertEqual(port.enter(other), .rejected)
      XCTAssertEqual(port.enter(.firmwareCall(0)), .rejected)
      XCTAssertEqual(port.enter(.monitorWait(1)), .rejected)
      XCTAssertEqual(port.enter(.portRead(0x414)), .rejected)
      // The tables describe the state; the firmware does not take it.
      XCTAssertTrue(port.admits(own))
      XCTAssertEqual(port.enter(own), .rejected)
      XCTAssertEqual(port.enter(own), .rejected, "and keeps not taking it")
    }
    XCTAssertEqual(
      machine.idleFirmwareCalls(cpu: 0),
      { var calls = HostedIdleFirmwareCalls(); calls.made = 4; calls.invalid = 4; return calls }(),
      "only firmware calls reach the firmware")
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 2)?.entries, 0)
    XCTAssertEqual(machine.idleContextLossCount(cpu: 0), 0)
    // The other CPU of the cluster has its own firmware answer.
    machine.run(cpu: 1) {
      machine.sendReschedule(to: 1)
      XCTAssertEqual(port.enter(own), .woken)
    }
    // Taking the state again, and a new table, both end the rejection.
    XCTAssertTrue(machine.setIdleFirmwareRejects(cpu: 0, index: 2, false))
    XCTAssertTrue(machine.setIdleFirmwareRejects(cpu: 0, index: 1, true))
    XCTAssertTrue(machine.installIdleStates(
      [.architectural, try state(1_000, 3_000, 10_000, timer: true)], cpus: 0..<1))
    machine.run(cpu: 0) {
      machine.sendReschedule(to: 0)
      XCTAssertEqual(port.enter(machine.idleEntry(cpu: 0, index: 1)!), .woken)
      XCTAssertEqual(port.enter(own), .rejected, "the table no longer has it")
    }
  }

  func testADeniedCallChangesNothingAndTheNextOneEnters() throws {
    let machine = try machine()
    let port = HostedIdleEntryPort(machine: machine)
    let deep = try XCTUnwrap(machine.idleEntry(cpu: 0, index: 2))
    XCTAssertFalse(machine.denyIdleFirmwareCalls(cpu: 4, count: 1))
    XCTAssertTrue(machine.denyIdleFirmwareCalls(cpu: 0, count: 2))
    let stays = Recorder<HostedIdleEntryStay>()
    let checks = Recorder<Bool>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      machine.runUserBranches(target: 0x7000)
      stays.append(port.enter(deep))
      stays.append(port.enter(deep))
      checks.append(machine.inheritedUserBranchTarget == 0x7000)
      // A rejected parameter does not use up a denial, and the wait is not
      // a firmware call.
      stays.append(port.enter(.firmwareCall(0)))
      stays.append(port.enter(deep))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 2 }
    XCTAssertEqual(stays.values, [.refused, .refused, .rejected])
    XCTAssertEqual(checks.values, [true], "a denied call powered nothing down")
    machine.sendReschedule(to: 0)
    machine.advanceCounter(by: 60_000)
    thread.join()
    XCTAssertEqual(stays.values.last, .stayed(contextLost: true))
    let calls = try XCTUnwrap(machine.idleFirmwareCalls(cpu: 0))
    XCTAssertEqual(calls.made, 4)
    XCTAssertEqual(calls.denied, 2)
    XCTAssertEqual(calls.invalid, 1)
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 2)?.entries, 1)
  }

  func testAStateThatLosesContextIsRefusedWhileTheCPUHoldsWhatItWouldLose() throws {
    let machine = try machine()
    let port = HostedIdleEntryPort(machine: machine)
    let deep = try XCTUnwrap(machine.idleEntry(cpu: 0, index: 2))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertEqual(port.enter(deep), .refused, "interrupts are not masked")
      XCTAssertEqual(machine.enterIdleState(2), .refused(.interruptsUnmasked))
    }
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 2)?.entries, 0)
    XCTAssertEqual(machine.idleContextLossCount(cpu: 0), 0)
  }

  func testTheWaitIsThereWhateverTheTableBeginsWith() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 1, counter: .manual(start: start)))
    let port = HostedIdleEntryPort(machine: machine)
    // The table's first state is a firmware state with a latency.
    XCTAssertTrue(machine.installIdleStates([try state(200, 700, 2_000)], cpus: 0..<1))
    let first = try XCTUnwrap(parameter(machine.idleEntry(cpu: 0, index: 0)))
    let stays = Recorder<HostedIdleEntryStay>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      XCTAssertTrue(port.admits(.architectural))
      stays.append(port.enter(.architectural))
      stays.append(port.enter(.firmwareCall(first)))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 0 }
    XCTAssertEqual(stays.count, 0)
    machine.sendReschedule(to: 0)
    // The wait has no latency: the CPU runs again with no time passing,
    // and the interrupt, masked, is still pending for the firmware call.
    thread.join()
    XCTAssertEqual(stays.values, [.stayed(contextLost: false), .woken])
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 0)?.entries, 0, "not a stay in the table's first state")
  }
}
