import ACPIPowerDevices
import ACPIPowerFirmware
import EmbeddedController
import Synchronization
import TarwinDeviceKit
import XCTest

/// The machine-composition half of smart-battery power support: inventory
/// through the host endpoint already attached for firmware, then exact
/// alarm routing seeded with that inventory.
final class SmartBatteryPowerCompositionTests: XCTestCase {
  private struct Transaction: Equatable, Sendable {
    var protocolValue: UInt8
    var address: UInt8
    var command: UInt8
    var data: [UInt8]
  }

  /// A command-boundary smart-battery endpoint with only the words this
  /// composition fixture implements. Unsupported commands complete with the
  /// device-error status, while the shared battery address does not
  /// acknowledge in the fixture's initially unselected state.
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

  private final class RecordingRuntime: SmartBatteryPowerRuntime {
    struct Recorded: Sendable {
      var routed: [(hostPath: String, bridge: SmartBatteryAlarmBridge)] = []
      var removed: [String] = []
    }

    let endpoint: (any EmbeddedControllerSMBusEndpoint)?
    private let recorded = Mutex(Recorded())

    init(endpoint: (any EmbeddedControllerSMBusEndpoint)?) { self.endpoint = endpoint }

    func smbusEndpoint(hostPath: String) -> (any EmbeddedControllerSMBusEndpoint)? {
      endpoint
    }
    func routeSmartBatteryAlarms(hostPath: String, bridge: SmartBatteryAlarmBridge) {
      recorded.withLock { $0.routed.append((hostPath: hostPath, bridge: bridge)) }
    }
    func removeSmartBatteryAlarmRoutes(hostPath: String) {
      recorded.withLock { $0.removed.append(hostPath) }
    }
    var outcome: Recorded { recorded.withLock { $0 } }
  }

  private func alarm(_ address: UInt8, _ first: UInt8, _ second: UInt8) -> ECSMBusAlarm {
    ECSMBusAlarm(
      path: "\\_SB.PCI0.EC0.SMB0", address: address,
      data: ECSMBusAlarmData(first: first, second: second))
  }

  func testCompositionRefusesAHostWithoutAnAttachedEndpoint() {
    let runtime = RecordingRuntime(endpoint: nil)
    let targets = SmartBatteryPowerTargets(
      batteryPathsBySlot: [1: "\\_SB.BAT0"], chargerPath: nil
    ) { _, _ in }

    XCTAssertThrowsError(
      try SmartBatteryPowerComposition(
        runtime: runtime, hostPath: "\\_SB.PCI0.EC0.SMB0", targets: targets)
    ) { error in
      XCTAssertEqual(
        error as? SmartBatteryPowerCompositionError,
        .endpointUnavailable("\\_SB.PCI0.EC0.SMB0"))
    }
    XCTAssertTrue(runtime.outcome.routed.isEmpty)
    XCTAssertTrue(runtime.outcome.removed.isEmpty)
  }

  func testPacketErrorCheckingReachesEveryCompositionProbeTransaction() throws {
    let endpoint = FixtureSMBusEndpoint(words: [
      SmartBatteryAddress.charger.rawValue: [
        SmartBatteryChargerCommand.chargerSpecificationInfo: 0x0002,
        SmartBatteryChargerCommand.chargerStatus: 0x8010,
      ],
      SmartBatteryAddress.systemManagerOrSelector.rawValue: [
        SmartBatteryManagerCommand.state: 0x0000,
        SmartBatteryManagerCommand.information: 0x0083,
      ],
    ])
    let runtime = RecordingRuntime(endpoint: endpoint)
    let targets = SmartBatteryPowerTargets(batteryPathsBySlot: [:], chargerPath: nil) { _, _ in }

    let composition = try SmartBatteryPowerComposition(
      runtime: runtime, hostPath: "\\_SB.PCI0.EC0.SMB0", targets: targets,
      usesPacketErrorChecking: true)

    XCTAssertEqual(composition.fixedInventory.charger.sample?.status.rawValue, 0x8010)
    XCTAssertFalse(endpoint.transactions.isEmpty)
    XCTAssertTrue(
      endpoint.transactions.allSatisfy {
        $0.protocolValue & ECSMBusProtocol.packetErrorChecking != 0
      })
  }

  func testCompositionInventoriesBeforeRoutingAndSeedsTheBridge() throws {
    // ChargerSpecInfo is revision 1.1 without selector support, ChargerStatus
    // has AC present, BatterySystemState is all zero, and BatterySystemInfo
    // says manager revision 1.0 with slots one and two supported but absent.
    let endpoint = FixtureSMBusEndpoint(words: [
      SmartBatteryAddress.charger.rawValue: [
        SmartBatteryChargerCommand.chargerSpecificationInfo: 0x0002,
        SmartBatteryChargerCommand.chargerStatus: 0x8010,
      ],
      SmartBatteryAddress.systemManagerOrSelector.rawValue: [
        SmartBatteryManagerCommand.state: 0x0000,
        SmartBatteryManagerCommand.information: 0x0083,
      ],
    ])
    let runtime = RecordingRuntime(endpoint: endpoint)
    struct Notified: Sendable { var events: [(path: String, value: UInt64)] = [] }
    let notified = Mutex(Notified())
    let targets = SmartBatteryPowerTargets(
      batteryPathsBySlot: [1: "\\_SB.BAT0", 2: "\\_SB.BAT1"], chargerPath: "\\_SB.AC0"
    ) { path, value in
      notified.withLock { $0.events.append((path: path, value: value)) }
    }

    let composition = try SmartBatteryPowerComposition(
      runtime: runtime, hostPath: "\\_SB.PCI0.EC0.SMB0", targets: targets)

    XCTAssertEqual(composition.hostPath, "\\_SB.PCI0.EC0.SMB0")
    XCTAssertEqual(composition.fixedInventory.charger.sample?.status.rawValue, 0x8010)
    XCTAssertEqual(
      composition.fixedInventory.managerOrSelector.sample?.state.rawValue, 0x0000)
    guard case .addressNotAcknowledged = composition.fixedInventory.selectedBattery else {
      return XCTFail("the unselected shared battery address should not acknowledge")
    }
    XCTAssertEqual(composition.slotInventory.control, .systemManager)
    XCTAssertEqual(composition.slotInventory.restoration, .unchanged)
    XCTAssertEqual(composition.slotInventory.entries.map(\.slot), [1, 2, 3, 4])
    XCTAssertEqual(
      composition.slotInventory.entries.map(\.probe),
      [.notPresent, .notPresent, .unsupportedSlot, .unsupportedSlot])

    // Slot inventory first reads only the manager's two common control
    // words; absent slots cause no selection writes or battery reads. Fixed
    // inventory then probes charger, manager and shared battery in address
    // order, closest to the start of alarm routing.
    let transactions = endpoint.transactions
    func transaction(_ address: UInt8, _ command: UInt8) -> Transaction {
      Transaction(
        protocolValue: ECSMBusProtocol.readWord, address: address, command: command, data: [])
    }
    XCTAssertEqual(
      transactions,
      [
        transaction(0x0a, 0x01), transaction(0x0a, 0x04),
        transaction(0x09, 0x11), transaction(0x09, 0x13),
        transaction(0x0a, 0x01), transaction(0x0a, 0x04),
        transaction(0x0b, 0x01),
      ])

    XCTAssertEqual(runtime.outcome.routed.map(\.hostPath), ["\\_SB.PCI0.EC0.SMB0"])
    guard let bridge = runtime.outcome.routed.first?.bridge else {
      return XCTFail("the composition never routed a bridge")
    }

    // The bridge was seeded with the probed all-zero manager state. This
    // alarm's insertion of slots one and two is therefore precise static-
    // information-change evidence rather than a conservative device check.
    XCTAssertTrue(bridge.handle(alarm(0x0a, 0x03, 0x00)))
    XCTAssertEqual(
      notified.withLock { $0.events.map(\.path) }, ["\\_SB.BAT0", "\\_SB.BAT1"])
    XCTAssertEqual(notified.withLock { $0.events.map(\.value) }, [0x81, 0x81])

    composition.detach()
    composition.detach()
    XCTAssertEqual(runtime.outcome.removed, ["\\_SB.PCI0.EC0.SMB0"])
  }
}
