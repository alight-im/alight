import ACPIPowerDevices
import ACPIPowerFirmware
import EmbeddedController
import Synchronization
import XCTest

/// Decoding and notification translation of smart-battery SMBus alarms.
final class SmartBatteryAlarmTests: XCTestCase {
  private func alarm(_ address: UInt8, _ first: UInt8, _ second: UInt8) -> ECSMBusAlarm {
    ECSMBusAlarm(
      path: "\\_SB.PCI0.EC0.SMB0", address: address,
      data: ECSMBusAlarmData(first: first, second: second))
  }

  func testAlarmWordOrderAndBatteryStatusBits() throws {
    let evidence = SmartBatteryAlarmEvidence(alarm(0x0b, 0x85, 0x8a))
    let status = try XCTUnwrap(evidence)
    XCTAssertEqual(status.word, 0x8a85)
    guard case .battery(let battery) = status.source else {
      return XCTFail("the smart battery address did not decode as a battery")
    }
    XCTAssertEqual(battery.error, .overflow)
    XCTAssertTrue(battery.initialized)
    XCTAssertFalse(battery.fullyDischarged)
    XCTAssertFalse(battery.fullyCharged)
    XCTAssertFalse(battery.discharging)
    XCTAssertTrue(battery.remainingCapacityAlarm)
    XCTAssertFalse(battery.remainingTimeAlarm)
    XCTAssertTrue(battery.terminateDischarge)
    XCTAssertFalse(battery.overTemperature)
    XCTAssertFalse(battery.terminateCharge)
    XCTAssertTrue(battery.overCharged)
    XCTAssertTrue(battery.capacityAlarm)
    XCTAssertTrue(battery.safetyAlarm)
  }

  func testManagerStateKeepsPresenceSelectorAndControlStateApart() throws {
    let evidence = try XCTUnwrap(SmartBatteryAlarmEvidence(alarm(0x0a, 0x05, 0x30)))
    guard case .systemManagerOrSelector(let state) = evidence.source else {
      return XCTFail("the manager address did not decode as a manager")
    }
    XCTAssertEqual(state.batteryPresenceMask, 0x05)
    XCTAssertEqual(state.selectedBatteryMask, 0x03)
    XCTAssertEqual(state.controlStateBits, 0)
  }

  func testChargerStateDecodesTheChargerStatusBits() throws {
    let evidence = try XCTUnwrap(SmartBatteryAlarmEvidence(alarm(0x09, 0x10, 0x80)))
    guard case .charger(let charger) = evidence.source else {
      return XCTFail("the charger address did not decode as a charger")
    }
    XCTAssertTrue(charger.acPowerPresent)
    XCTAssertTrue(charger.level2Charging)
    XCTAssertFalse(charger.batteryPresent)
    XCTAssertEqual(charger.chargeStateBits, 0x0010)
  }

  func testOnlyTheSmartBatterySubsystemAddressesAreEvidence() {
    XCTAssertNil(SmartBatteryAlarmEvidence(alarm(0x0c, 0, 0)))
    XCTAssertNotNil(SmartBatteryAlarmEvidence(alarm(0x09, 0, 0)))
    XCTAssertNotNil(SmartBatteryAlarmEvidence(alarm(0x0a, 0, 0)))
    XCTAssertNotNil(SmartBatteryAlarmEvidence(alarm(0x0b, 0, 0)))
  }

  func testABatteryAlarmIsDynamicBatteryStatus() {
    let bridge = SmartBatteryAlarmBridge()
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0b, 0x80, 0x02)),
      [SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80)])
  }

  func testTheFirstManagerAlarmIsAConservativeDeviceCheck() {
    let bridge = SmartBatteryAlarmBridge()
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0a, 0x01, 0x00)),
      [
        SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0),
        SmartBatteryAlarmUpdate(target: .charger, notification: 0),
      ])
  }

  func testAManagerPresenceTransitionNamesExactlyTheSlotsThatChanged() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x0a, 0x01, 0x00))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0a, 0x03, 0x00)),
      [SmartBatteryAlarmUpdate(target: .batteries(slots: 0x02), notification: 0x81)])
  }

  func testASimultaneousPresenceAndSelectorTransitionNotifiesSlotsOnlyOnce() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x0a, 0x01, 0x10))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0a, 0x03, 0x20)),
      [SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x81)])
  }

  func testAManagerControlTransitionIsBatteryStatusAndAChargerCheck() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x0a, 0x01, 0x00))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0a, 0x11, 0x00)),
      [
        SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80),
        SmartBatteryAlarmUpdate(target: .charger, notification: 0),
      ])
  }

  func testASelectorTransitionRequiresStaticIdentityToBeReread() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x0a, 0x01, 0x10))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0a, 0x01, 0x20)),
      [SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x81)])
  }

  func testAChargerACTransitionStalesBatteryAndChargerStatus() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x09, 0x10, 0x00))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x09, 0x10, 0x80)),
      [
        SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80),
        SmartBatteryAlarmUpdate(target: .charger, notification: 0x80),
      ])
  }

  func testAChargerOperationTransitionIsDynamicBatteryStatus() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x09, 0x10, 0x00))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x09, 0x11, 0x00)),
      [SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80)])
  }

  func testAChargerBatteryPresenceTransitionIsStaticBatteryInformation() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x09, 0x10, 0x00))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x09, 0x10, 0x40)),
      [SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x81)])
  }

  func testAnIdenticalRepeatedAlarmIsStillAConservativeChangeEvent() {
    let bridge = SmartBatteryAlarmBridge()
    _ = bridge.updates(for: alarm(0x0a, 0x01, 0x00))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0a, 0x01, 0x00)),
      [
        SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0),
        SmartBatteryAlarmUpdate(target: .charger, notification: 0),
      ])
  }

  func testASeededManagerWordMakesTheFirstAlarmATransition() {
    let bridge = SmartBatteryAlarmBridge(
      initialSystemState: SmartBatterySystemState(rawValue: 0x0001))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x0a, 0x03, 0x00)),
      [SmartBatteryAlarmUpdate(target: .batteries(slots: 0x02), notification: 0x81)])
  }

  func testASeededChargerWordMakesTheFirstAlarmATransition() {
    let bridge = SmartBatteryAlarmBridge(
      initialChargerStatus: SmartBatteryChargerStatus(rawValue: 0x0010))
    XCTAssertEqual(
      bridge.updates(for: alarm(0x09, 0x10, 0x80)),
      [
        SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80),
        SmartBatteryAlarmUpdate(target: .charger, notification: 0x80),
      ])
  }

  func testRegisteredNotifiersReceiveTheTranslatedNotifications() {
    struct Recorded: Sendable {
      var batteries: [(value: UInt64, slots: UInt8?)] = []
      var chargers: [UInt64] = []
    }
    let recorded = Mutex(Recorded())
    let bridge = SmartBatteryAlarmBridge(
      battery: { value, slots in
        recorded.withLock { $0.batteries.append((value: value, slots: slots)) }
      },
      charger: { value in
        recorded.withLock { $0.chargers.append(value) }
      })

    XCTAssertTrue(bridge.handle(alarm(0x0a, 0x01, 0x00)))
    let outcome = recorded.withLock { $0 }
    XCTAssertEqual(outcome.batteries.map(\.value), [0])
    XCTAssertEqual(outcome.batteries.map(\.slots), [nil])
    XCTAssertEqual(outcome.chargers, [0])
    XCTAssertFalse(bridge.handle(alarm(0x0c, 0x01, 0x00)))
  }

  func testPowerTargetsMapSubsystemSlotsToNamespaceDevicesInOrder() {
    struct Recorded: Sendable { var notifications: [(path: String, value: UInt64)] = [] }
    let recorded = Mutex(Recorded())
    let targets = SmartBatteryPowerTargets(
      batteryPathsBySlot: [1: "\\_SB.BAT0", 2: "\\_SB.BAT1"], chargerPath: "\\_SB.AC"
    ) { path, value in
      recorded.withLock { $0.notifications.append((path: path, value: value)) }
    }
    let bridge = targets.makeAlarmBridge()

    XCTAssertTrue(bridge.handle(alarm(0x0a, 0x01, 0x00)))
    var outcome = recorded.withLock { $0.notifications }
    XCTAssertEqual(
      outcome.map(\.path), ["\\_SB.BAT0", "\\_SB.BAT1", "\\_SB.AC"])
    XCTAssertEqual(outcome.map(\.value), [0, 0, 0])

    XCTAssertTrue(bridge.handle(alarm(0x0a, 0x03, 0x00)))
    outcome = recorded.withLock { Array($0.notifications.dropFirst(3)) }
    XCTAssertEqual(outcome.map(\.path), ["\\_SB.BAT1"])
    XCTAssertEqual(outcome.map(\.value), [0x81])
  }

  /// A recording smart-battery route table standing in for the platform
  /// process's EC runtime, so the service composition can be checked
  /// without a machine.
  private final class RecordingRoutes: SmartBatteryAlarmRouteTable {
    struct Recorded: Sendable {
      var routed: [(hostPath: String, bridge: SmartBatteryAlarmBridge)] = []
      var removed: [String] = []
    }
    private let recorded = Mutex(Recorded())

    func routeSmartBatteryAlarms(hostPath: String, bridge: SmartBatteryAlarmBridge) {
      recorded.withLock { $0.routed.append((hostPath: hostPath, bridge: bridge)) }
    }
    func removeSmartBatteryAlarmRoutes(hostPath: String) {
      recorded.withLock { $0.removed.append(hostPath) }
    }
    var outcome: Recorded { recorded.withLock { $0 } }
  }

  func testAServiceRoutesItsExactHostAndDetachesExactlyOnce() {
    let routes = RecordingRoutes()
    let targets = SmartBatteryPowerTargets(
      batteryPathsBySlot: [1: "\\_SB.BAT0"], chargerPath: nil
    ) { _, _ in }
    let service = SmartBatteryAlarmService(
      routes: routes, hostPath: "\\_SB.PCI0.EC0.SMB0", targets: targets)

    var outcome = routes.outcome
    XCTAssertEqual(outcome.routed.map(\.hostPath), ["\\_SB.PCI0.EC0.SMB0"])
    XCTAssertEqual(outcome.routed.count, 1)
    XCTAssertEqual(outcome.removed, [])

    service.detach()
    service.detach()
    outcome = routes.outcome
    XCTAssertEqual(outcome.removed, ["\\_SB.PCI0.EC0.SMB0"])
    XCTAssertEqual(outcome.routed.count, 1)
  }

  func testAServiceWithoutDetachRemovesItsRoutesAtDeinitialization() {
    let routes = RecordingRoutes()
    let targets = SmartBatteryPowerTargets(
      batteryPathsBySlot: [:], chargerPath: nil
    ) { _, _ in }
    do {
      _ = SmartBatteryAlarmService(
        routes: routes, hostPath: "\\_SB.PCI0.EC0.SMB0", targets: targets)
    }
    XCTAssertEqual(routes.outcome.removed, ["\\_SB.PCI0.EC0.SMB0"])
  }

  func testTheRoutedBridgeTranslatesAlarmsIntoTheMachineMapping() {
    struct Notified: Sendable { var events: [(path: String, value: UInt64)] = [] }
    let notified = Mutex(Notified())
    let routes = RecordingRoutes()
    let targets = SmartBatteryPowerTargets(
      batteryPathsBySlot: [1: "\\_SB.BAT0", 3: "\\_SB.BAT2"], chargerPath: "\\_SB.AC0"
    ) { path, value in
      notified.withLock { $0.events.append((path: path, value: value)) }
    }
    let service = SmartBatteryAlarmService(
      routes: routes, hostPath: "\\_SB.PCI0.EC0.SMB0", targets: targets)
    guard let bridge = routes.outcome.routed.first?.bridge else {
      return XCTFail("the service never routed a bridge")
    }

    // The first manager alarm is the conservative device check of every
    // registered battery and the charger, in slot order.
    XCTAssertTrue(bridge.handle(alarm(0x0a, 0x01, 0x00)))
    XCTAssertEqual(
      notified.withLock { $0.events.map(\.path) },
      ["\\_SB.BAT0", "\\_SB.BAT2", "\\_SB.AC0"])
    XCTAssertEqual(notified.withLock { $0.events.map(\.value) }, [0, 0, 0])

    // A battery-address alarm is dynamic battery status for every battery;
    // the charger is not a battery.
    XCTAssertTrue(bridge.handle(alarm(0x0b, 0x80, 0x02)))
    let after = notified.withLock { Array($0.events.dropFirst(3)) }
    XCTAssertEqual(after.map(\.path), ["\\_SB.BAT0", "\\_SB.BAT2"])
    XCTAssertEqual(after.map(\.value), [0x80, 0x80])

    service.detach()
  }

  func testAServiceSeedsItsRoutedBridgeFromAnInventory() {
    struct Notified: Sendable { var events: [(path: String, value: UInt64)] = [] }
    let notified = Mutex(Notified())
    let routes = RecordingRoutes()
    let targets = SmartBatteryPowerTargets(
      batteryPathsBySlot: [1: "\\_SB.BAT0", 2: "\\_SB.BAT1"], chargerPath: nil
    ) { path, value in
      notified.withLock { $0.events.append((path: path, value: value)) }
    }
    let inventory = SmartBatterySubsystemInventory(
      charger: .addressNotAcknowledged,
      managerOrSelector: .sample(
        SmartBatteryManagerSample(
          state: SmartBatterySystemState(rawValue: 0x0001),
          information: SmartBatterySystemInfo(rawValue: 0x0003))),
      selectedBattery: .addressNotAcknowledged)
    let service = SmartBatteryAlarmService(
      routes: routes, hostPath: "\\_SB.PCI0.EC0.SMB0", targets: targets,
      inventory: inventory)
    guard let bridge = routes.outcome.routed.first?.bridge else {
      return XCTFail("the service never routed a bridge")
    }

    XCTAssertTrue(bridge.handle(alarm(0x0a, 0x03, 0x00)))
    XCTAssertEqual(notified.withLock { $0.events.map(\.path) }, ["\\_SB.BAT1"])
    XCTAssertEqual(notified.withLock { $0.events.map(\.value) }, [0x81])
    service.detach()
  }

}
