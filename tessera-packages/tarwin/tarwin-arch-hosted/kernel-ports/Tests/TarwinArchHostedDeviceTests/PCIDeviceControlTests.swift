import Foundation
import TarwinArchHostedMachine
import TarwinDevice
import XCTest

@testable import TarwinArchHostedDevice

private func pciControlOffset(requester: UInt16) -> UInt64 {
  UInt64(requester >> 8) << 20 | UInt64((requester >> 3) & 0x1f) << 15
    | UInt64(requester & 7) << 12
}

private struct MissingHardware: Error {}

/// tarwin-device's power and reset controllers over the hosted PCI power
/// register and a power-controlled slot. The adapter supplies no scripted
/// completion: power recovery, cold-reset recovery and refusal while power is
/// absent are the hosted hierarchy's own behavior.
final class HostedPCIDeviceControlTests: XCTestCase {
  private func poweredHierarchy() throws -> (
    machine: HostedMachine, bridge: HostedPCIHostBridge,
    configuration: HostedPCIConfigurationWindow, functionOffset: UInt64,
    bridgeOffset: UInt64, functionRequester: UInt16, portRequester: UInt16
  ) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let bridge = try XCTUnwrap(
      HostedPCIHostBridge(
        machine: machine, firstBus: 0, lastBus: 7,
        memoryBase: 0x8000_0000, memoryBytes: 0x1000_0000))
    let port = try XCTUnwrap(bridge.addRootPort(device: 1, powerController: true))
    var description = HostedPCIFunctionDescription(vendor: 0x1af4, device: 0x1050, classCode: 0x020000)
    description.keepsStateInLowPower = true
    let function = try XCTUnwrap(bridge.insert(description, below: port))
    machine.advanceCounter(by: bridge.timing.resetRecoveryTicks)

    var access = HostedPCIConfigurationAccess(bridge: bridge)
    let portRequester = try XCTUnwrap(port.address).requester
    // Primary 0, secondary 1, subordinate 1.
    access.write32(segment: 0, requester: portRequester, offset: 0x18, value: 1 << 8 | 1 << 16)
    let functionRequester = try XCTUnwrap(function.address).requester
    let configuration = bridge.configuration
    return (
      machine, bridge, configuration, pciControlOffset(requester: functionRequester),
      pciControlOffset(requester: portRequester), functionRequester, portRequester
    )
  }

  private func control(
    machine: HostedMachine, bridge: HostedPCIHostBridge,
    functionRequester: UInt16, portRequester: UInt16, slotControl: Bool
  ) throws -> HostedPCIDeviceControl {
    guard let hardware = HostedPCIDeviceControl(
      machine: machine, bridge: bridge,
      functionRequester: functionRequester, bridgeRequester: portRequester,
      slotControlOffset: slotControl ? 0x98 : nil,
      routes: PciResetRoutes(express: 0x80, advanced: 0, exclusiveBus: true))
    else {
      XCTFail("the test hierarchy's requesters are outside its bridge")
      throw MissingHardware()
    }
    return hardware
  }

  func testPciPowerTransitionsUseTheBusRegisterAndRealSlotPowerRecovery() throws {
    let (machine, bridge, configuration, functionOffset, bridgeOffset, functionRequester, portRequester) = try poweredHierarchy()
    var hardware = try control(
      machine: machine, bridge: bridge, functionRequester: functionRequester,
      portRequester: portRequester, slotControl: true)
    var controller = try XCTUnwrap(
      DevicePowerController(
        supported: DevicePowerState.d0.bit | DevicePowerState.d3hot.bit
          | DevicePowerState.d3cold.bit))

    // The bus write happens at once; completion waits for the function's own
    // power-state recovery, not a timeout invented by the adapter.
    XCTAssertEqual(controller.transition(to: .d3hot, hardware: &hardware), .uncertain)
    XCTAssertEqual(controller.pendingTarget, .d3hot)
    machine.advanceCounter(by: bridge.timing.powerRecoveryTicks - 1)
    XCTAssertEqual(controller.transition(to: .d3hot, hardware: &hardware), .uncertain)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(controller.transition(to: .d3hot, hardware: &hardware), .complete)
    XCTAssertEqual(configuration.loadIfPresent(offset: functionOffset + 0x44, width: 1)! & 3, 3)

    // D3cold leaves D3hot in the bus register and then asks the slot to
    // take power away. That is a real slot command, not completion of the
    // register store; while it runs the function is still reachable.
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &hardware), .uncertain)
    machine.advanceCounter(by: bridge.timing.slotCommandTicks - 1)
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &hardware), .uncertain)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &hardware), .complete)
    XCTAssertEqual(controller.current, .d3cold)
    XCTAssertNotEqual(
      configuration.loadIfPresent(offset: bridgeOffset + 0x98, width: 2)! & (1 << 10), 0)
    XCTAssertNil(configuration.loadIfPresent(offset: functionOffset, width: 4))
    XCTAssertEqual(hardware.readBusPower(), .state(.d3cold))

    // Powering the slot is only the domain step. Configuration does not
    // complete again until the slot command has actuated power and the
    // hosted cold-reset recovery after it has elapsed.
    XCTAssertEqual(controller.transition(to: .d0, hardware: &hardware), .uncertain)
    XCTAssertEqual(
      configuration.loadIfPresent(offset: bridgeOffset + 0x98, width: 2)! & (1 << 10), 0)
    machine.advanceCounter(
      by: bridge.timing.slotCommandTicks + bridge.timing.resetRecoveryTicks - 1)
    XCTAssertEqual(controller.transition(to: .d0, hardware: &hardware), .uncertain)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(controller.transition(to: .d0, hardware: &hardware), .complete)
    XCTAssertEqual(controller.current, .d0)
    XCTAssertEqual(hardware.readBusPower(), .state(.d0))
  }

  func testStatesTheHostedPciFunctionOrFixedSlotDoesNotHaveAreUnsupported() throws {
    let (machine, bridge, configuration, functionOffset, _, functionRequester, portRequester) = try poweredHierarchy()
    var hardware = try control(
      machine: machine, bridge: bridge, functionRequester: functionRequester,
      portRequester: portRequester, slotControl: false)
    var controller = try XCTUnwrap(
      DevicePowerController(
        supported: DevicePowerState.d0.bit | DevicePowerState.d1.bit
          | DevicePowerState.d3cold.bit))

    XCTAssertEqual(controller.transition(to: .d1, hardware: &hardware), .unsupported)
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &hardware), .unsupported)
    XCTAssertNil(controller.pendingTarget)
    XCTAssertEqual(controller.current, .d0)
    XCTAssertEqual(configuration.loadIfPresent(offset: functionOffset + 0x44, width: 1)! & 3, 0)
  }

  func testTheSameHardwareHandleRunsTarwinDevicesPciResetSequence() throws {
    let (machine, bridge, _, _, _, functionRequester, portRequester) = try poweredHierarchy()
    var hardware = try control(
      machine: machine, bridge: bridge, functionRequester: functionRequester,
      portRequester: portRequester, slotControl: true)
    var reset = DeviceResetController()

    XCTAssertEqual(reset.reset(.platform, hardware: &hardware), .unsupported)
    XCTAssertEqual(reset.reset(.function, hardware: &hardware), .uncertain)
    XCTAssertEqual(reset.pending, .function)
    machine.advanceCounter(by: bridge.timing.resetRecoveryTicks - 1)
    XCTAssertEqual(reset.reset(.function, hardware: &hardware), .uncertain)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(reset.reset(.function, hardware: &hardware), .complete)
    XCTAssertNil(reset.pending)
  }

  private func best(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<repetitions {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  /// Nanoseconds for repeated domain/bus/read control of the slotted
  /// endpoint when `population` functions exist on the root bus.
  private func controlCost(population: Int, operations: Int) throws -> UInt64 {
    let (machine, bridge, _, _, _, functionRequester, portRequester) = try poweredHierarchy()
    var added = 1
    for device in 0..<UInt8(32) where device != 1 && added < population {
      let description = HostedPCIFunctionDescription(
        vendor: 0x1af4, device: UInt16(0x2000 + UInt16(device)), classCode: 0x020000)
      XCTAssertNotNil(bridge.addIntegratedEndpoint(description, device: device))
      added += 1
    }
    var hardware = try control(
      machine: machine, bridge: bridge, functionRequester: functionRequester,
      portRequester: portRequester, slotControl: true)
    var successes = 0
    let elapsed = best(5) {
      for _ in 0..<operations {
        if hardware.writeBusPower(.d0) == .complete,
          hardware.configurePowerDomain(for: .d0) == .complete,
          hardware.readBusPower() == .state(.d0)
        {
          successes += 1
        }
      }
    }
    XCTAssertEqual(successes, operations * 5)
    return elapsed
  }

  /// Configuration and slot-control access are indexed by requester; they
  /// must not scan the rest of the root bus.
  func testBenchmarkPciDeviceControlDoesNotGrowWithRootBusPopulation() throws {
    let operations = 200
    _ = try controlCost(population: 2, operations: operations)
    let small = try controlCost(population: 2, operations: operations)
    let large = try controlCost(population: 32, operations: operations)
    print(
      "PCI device control, \(operations) cycles:",
      "\(small) ns with 2 root functions, \(large) ns with 32")
    XCTAssertLessThan(large, small * 4 + 1_000_000)
  }
}
