import ACPIPowerDevices
import ACPIPowerFirmware
import EmbeddedController
import Synchronization
import TarwinDeviceKit
import XCTest

private let hostA = "\\_SB.PCI0.EC0.SMB0"
private let hostB = "\\_SB.PCI0.EC1.SMB1"

private func smartBatteryTargets() -> SmartBatteryPowerTargets {
  SmartBatteryPowerTargets(
    batteryPathsBySlot: [1: "\\_SB.BAT0", 2: "\\_SB.BAT1"], chargerPath: "\\_SB.AC0"
  ) { _, _ in }
}

/// The machine-level composition: exact per-host attachment, replacement
/// and detachment of smart-battery power compositions keyed by host path.
final class SmartBatteryMachineCompositionTests: XCTestCase {
  private struct Transaction: Equatable, Sendable {
    var protocolValue: UInt8
    var address: UInt8
    var command: UInt8
    var data: [UInt8]
  }

  /// The same command-boundary fixture shape the single-host composition
  /// tests use, with the endpoint presence swappable so a host can lose
  /// and regain its driver attachment.
  private final class FixtureSMBusEndpoint: EmbeddedControllerSMBusEndpoint {
    let query: UInt8 = 0x42
    let words: [UInt8: [UInt8: UInt16]]
    private let recorded = Mutex<[Transaction]>([])

    init(words: [UInt8: [UInt8: UInt16]]) { self.words = words }

    var transactions: [Transaction] { recorded.withLock { $0 } }

    func execute(
      protocol protocolValue: UInt8, address: UInt8, command: UInt8, data: [UInt8]
    ) -> Result<ECSMBusReply, DriverError> {
      recorded.withLock {
        $0.append(
          Transaction(
            protocolValue: protocolValue, address: address, command: command, data: data))
      }
      if (protocolValue & ~ECSMBusProtocol.packetErrorChecking) == ECSMBusProtocol.readWord,
        let word = words[address]?[command]
      {
        return .success(
          ECSMBusReply(
            status: ECSMBusStatus.ok,
            data: [UInt8(truncatingIfNeeded: word), UInt8(word >> 8)]))
      }
      let status =
        address == SmartBatteryAddress.battery.rawValue
        ? ECSMBusStatus.addressNotAcknowledged : ECSMBusStatus.deviceError
      return .success(ECSMBusReply(status: status))
    }

    func takeAlarm() -> Result<(address: UInt8, data: ECSMBusAlarmData)?, DriverError> {
      .success(nil)
    }
  }

  /// A runtime recording routing and removal as one ordered event stream,
  /// with endpoints per host path so the two hosts of a machine can differ.
  private final class MachineRuntime: SmartBatteryPowerRuntime {
    enum Event: Equatable, Sendable {
      case routed(String)
      case removed(String)
    }

    private struct EndpointState: Sendable {
      var byHost: [String: any EmbeddedControllerSMBusEndpoint] = [:]
      var loseAfterLookup = false
    }

    private let endpointState = Mutex(EndpointState())
    private let recorded = Mutex<[Event]>([])

    func setEndpoint(_ endpoint: any EmbeddedControllerSMBusEndpoint, hostPath: String) {
      endpointState.withLock { $0.byHost[hostPath] = endpoint }
    }
    func removeEndpoint(hostPath: String) {
      endpointState.withLock { $0.byHost[hostPath] = nil }
    }
    func loseEndpointAfterLookup() {
      endpointState.withLock { $0.loseAfterLookup = true }
    }

    func smbusEndpoint(hostPath: String) -> (any EmbeddedControllerSMBusEndpoint)? {
      endpointState.withLock { state in
        let endpoint = state.byHost[hostPath]
        if state.loseAfterLookup {
          state.loseAfterLookup = false
          state.byHost[hostPath] = nil
        }
        return endpoint
      }
    }
    func routeSmartBatteryAlarms(hostPath: String, bridge: SmartBatteryAlarmBridge) {
      recorded.withLock { $0.append(.routed(hostPath)) }
    }
    func removeSmartBatteryAlarmRoutes(hostPath: String) {
      recorded.withLock { $0.append(.removed(hostPath)) }
    }
    var events: [Event] { recorded.withLock { $0 } }
  }

  /// Manager revision 1.0 with slots one and two supported but absent,
  /// charger revision 1.1 without selector support and AC present.
  private func fixtureEndpoint() -> FixtureSMBusEndpoint {
    FixtureSMBusEndpoint(words: [
      SmartBatteryAddress.charger.rawValue: [
        SmartBatteryChargerCommand.chargerSpecificationInfo: 0x0002,
        SmartBatteryChargerCommand.chargerStatus: 0x8010,
      ],
      SmartBatteryAddress.systemManagerOrSelector.rawValue: [
        SmartBatteryManagerCommand.state: 0x0000,
        SmartBatteryManagerCommand.information: 0x0083,
      ],
    ])
  }

  func testHostWithoutTopologyAttachesAsNoComposition() throws {
    let runtime = MachineRuntime()
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostA)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { _ in nil }

    let composition = try machine.attach(hostPath: hostA)

    XCTAssertNil(composition)
    XCTAssertTrue(machine.hostPaths.isEmpty)
    XCTAssertTrue(runtime.events.isEmpty)
  }

  func testHostWithoutTopologyAttachesAsNoCompositionEvenWithoutAnEndpoint() throws {
    let runtime = MachineRuntime()
    let machine = SmartBatteryMachineComposition(runtime: runtime) { _ in nil }

    let composition = try machine.attach(hostPath: hostA)

    XCTAssertNil(composition)
    XCTAssertTrue(machine.hostPaths.isEmpty)
    XCTAssertTrue(runtime.events.isEmpty)
  }

  func testHostWithoutEndpointThrowsBeforeTouchingRouting() {
    let runtime = MachineRuntime()
    let machine = SmartBatteryMachineComposition(runtime: runtime) { path in
      path == hostA ? SmartBatteryHostTopology(targets: smartBatteryTargets()) : nil
    }

    XCTAssertThrowsError(try machine.attach(hostPath: hostA)) { error in
      XCTAssertEqual(
        error as? SmartBatteryPowerCompositionError, .endpointUnavailable(hostA))
    }
    XCTAssertTrue(machine.hostPaths.isEmpty)
    XCTAssertTrue(runtime.events.isEmpty)
  }

  func testAttachInventoriesAndRoutesExactlyOneHost() throws {
    let runtime = MachineRuntime()
    let endpoint = fixtureEndpoint()
    runtime.setEndpoint(endpoint, hostPath: hostA)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { path in
      path == hostA ? SmartBatteryHostTopology(targets: smartBatteryTargets()) : nil
    }

    let composition = try machine.attach(hostPath: hostA)

    XCTAssertEqual(machine.hostPaths, [hostA])
    XCTAssertTrue(machine.composition(hostPath: hostA) === composition)
    XCTAssertEqual(runtime.events, [.routed(hostA)])
    XCTAssertEqual(composition?.fixedInventory.charger.sample?.status.rawValue, 0x8010)
    XCTAssertFalse(endpoint.transactions.isEmpty)
  }

  func testReattachRetiresThePreviousCompositionBeforeRoutingTheReplacement() throws {
    let runtime = MachineRuntime()
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostA)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { path in
      path == hostA ? SmartBatteryHostTopology(targets: smartBatteryTargets()) : nil
    }

    let first = try machine.attach(hostPath: hostA)
    let second = try machine.attach(hostPath: hostA)

    XCTAssertNotNil(first)
    XCTAssertNotNil(second)
    XCTAssertFalse(first === second)
    XCTAssertTrue(machine.composition(hostPath: hostA) === second)
    XCTAssertEqual(runtime.events, [.routed(hostA), .removed(hostA), .routed(hostA)])
  }

  func testFailedReattachLeavesTheLiveCompositionUntouched() throws {
    let runtime = MachineRuntime()
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostA)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { path in
      path == hostA ? SmartBatteryHostTopology(targets: smartBatteryTargets()) : nil
    }

    let first = try machine.attach(hostPath: hostA)
    runtime.removeEndpoint(hostPath: hostA)

    XCTAssertThrowsError(try machine.attach(hostPath: hostA)) { error in
      XCTAssertEqual(
        error as? SmartBatteryPowerCompositionError, .endpointUnavailable(hostA))
    }
    XCTAssertTrue(machine.composition(hostPath: hostA) === first)
    XCTAssertEqual(runtime.events, [.routed(hostA)])
  }

  func testEndpointLostDuringReattachRetiresTheOldCompositionExactly() throws {
    let runtime = MachineRuntime()
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostA)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { path in
      path == hostA ? SmartBatteryHostTopology(targets: smartBatteryTargets()) : nil
    }

    try machine.attach(hostPath: hostA)
    runtime.loseEndpointAfterLookup()

    XCTAssertThrowsError(try machine.attach(hostPath: hostA)) { error in
      XCTAssertEqual(
        error as? SmartBatteryPowerCompositionError, .endpointUnavailable(hostA))
    }
    XCTAssertNil(machine.composition(hostPath: hostA))
    XCTAssertEqual(runtime.events, [.routed(hostA), .removed(hostA)])
  }

  func testDetachRemovesExactlyTheHostCompositionOnce() throws {
    let runtime = MachineRuntime()
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostA)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { path in
      path == hostA ? SmartBatteryHostTopology(targets: smartBatteryTargets()) : nil
    }

    try machine.attach(hostPath: hostA)
    machine.detach(hostPath: hostA)
    machine.detach(hostPath: hostA)

    XCTAssertNil(machine.composition(hostPath: hostA))
    XCTAssertTrue(machine.hostPaths.isEmpty)
    XCTAssertEqual(runtime.events, [.routed(hostA), .removed(hostA)])
  }

  func testDetachOfAnUnknownHostIsANoOp() {
    let runtime = MachineRuntime()
    let machine = SmartBatteryMachineComposition(runtime: runtime) { _ in nil }

    machine.detach(hostPath: hostA)

    XCTAssertTrue(runtime.events.isEmpty)
  }

  func testTwoHostsAreIndependentCompositions() throws {
    let runtime = MachineRuntime()
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostA)
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostB)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { _ in
      SmartBatteryHostTopology(targets: smartBatteryTargets())
    }

    try machine.attach(hostPath: hostA)
    try machine.attach(hostPath: hostB)
    machine.detach(hostPath: hostA)

    XCTAssertEqual(machine.hostPaths, [hostB])
    XCTAssertEqual(
      runtime.events, [.routed(hostA), .routed(hostB), .removed(hostA)])
  }

  func testDetachAllRetiresEveryCompositionInPathOrder() throws {
    let runtime = MachineRuntime()
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostA)
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostB)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { _ in
      SmartBatteryHostTopology(targets: smartBatteryTargets())
    }

    try machine.attach(hostPath: hostB)
    try machine.attach(hostPath: hostA)
    machine.detachAll()

    XCTAssertTrue(machine.hostPaths.isEmpty)
    XCTAssertEqual(
      runtime.events,
      [.routed(hostB), .routed(hostA), .removed(hostA), .removed(hostB)])
  }

  func testPacketErrorCheckingAndControlLocationPropagatePerHost() throws {
    let runtime = MachineRuntime()
    let endpoint = fixtureEndpoint()
    runtime.setEndpoint(endpoint, hostPath: hostA)
    runtime.setEndpoint(fixtureEndpoint(), hostPath: hostB)
    let machine = SmartBatteryMachineComposition(runtime: runtime) { path in
      if path == hostA {
        return SmartBatteryHostTopology(
          targets: smartBatteryTargets(), usesPacketErrorChecking: true)
      }
      return SmartBatteryHostTopology(targets: smartBatteryTargets())
    }

    try machine.attach(hostPath: hostA)
    try machine.attach(hostPath: hostB)

    XCTAssertTrue(
      endpoint.transactions.allSatisfy {
        $0.protocolValue & ECSMBusProtocol.packetErrorChecking != 0
      })
  }
}
