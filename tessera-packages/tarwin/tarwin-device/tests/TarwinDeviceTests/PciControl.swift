import Foundation
import TarwinDevice
import XCTest

final class PciControlTests: XCTestCase {
  private func advancePower(
    _ control: inout PciFunctionControl<PowerBus, ResetBus, PowerDomain>,
    _ machine: PowerMachine, target: DevicePowerState, first: DeviceControlCompletion
  ) -> DeviceControlCompletion {
    var result = first
    var polls = 0
    while result == .uncertain, polls < 2_000_000 {
      machine.clock += 100_000
      result = control.writeBusPower(target)
      polls += 1
    }
    return result
  }

  private func finishReset(
    _ control: inout PciFunctionControl<PowerBus, ResetBus, PowerDomain>,
    _ machine: ResetMachine, first: DeviceControlCompletion
  ) -> DeviceControlCompletion {
    var result = first
    var polls = 0
    while result == .uncertain, polls < 200_000 {
      machine.clock += 1_000_000
      result = control.pollReset(.function)
      polls += 1
    }
    return result
  }

  func testPowerAndResetSequencesAreMutuallyExclusiveAcrossAsynchronousCompletion() {
    let powerMachine = PowerMachine()
    let resetMachine = ResetMachine()
    let routes = PciResetRoutes.discover(exclusiveBus: false) {
      resetMachine.read(.function, $0)
    }!
    var control = PciFunctionControl(
      power: makePower(powerMachine),
      reset: PciFunctionReset(bus: ResetBus(machine: resetMachine), routes: routes))

    let startedPower = control.writeBusPower(.d3hot)
    XCTAssertEqual(startedPower, .uncertain)
    XCTAssertTrue(control.powerInProgress)
    XCTAssertEqual(control.startReset(.function), .busy)
    XCTAssertEqual(resetMachine.resets, 0)

    XCTAssertEqual(
      advancePower(&control, powerMachine, target: .d3hot, first: startedPower), .complete)
    XCTAssertFalse(control.powerInProgress)

    let startedReset = control.startReset(.function)
    XCTAssertEqual(startedReset, .uncertain)
    XCTAssertTrue(control.resetInProgress)
    let powerWrites = powerMachine.writes.count
    XCTAssertEqual(control.writeBusPower(.d0), .busy)
    XCTAssertEqual(control.readBusPower(), .uncertain)
    XCTAssertEqual(control.configurePowerDomain(for: .d0), .busy)
    XCTAssertEqual(powerMachine.writes.count, powerWrites)

    XCTAssertEqual(finishReset(&control, resetMachine, first: startedReset), .complete)
    XCTAssertFalse(control.resetInProgress)
    XCTAssertEqual(control.writeBusPower(.d0), .uncertain)
    XCTAssertTrue(control.powerInProgress)
  }

  func testHardwareProgressIsSequenceEvidenceNotALogicalTarget() {
    let machine = PowerMachine()
    var power = makePower(machine)
    XCTAssertFalse(power.inProgress)
    let first = power.writeBusPower(.d3hot)
    XCTAssertEqual(first, .uncertain)
    XCTAssertTrue(power.inProgress)
    machine.clock += 10_000_000
    XCTAssertEqual(power.writeBusPower(.d3hot), .complete)
    XCTAssertFalse(power.inProgress)
  }
}
