import PlatformClocks
import PlatformDevices
import RealTimeClockDriver
import Synchronization
import TarwinDeviceKit
import XCTest

// A machine whose clock firmware keeps: a Time and Alarm device, compiled
// from this ASL with iasl (ACPICA). Its time does not run; `EXPR` is the
// hardware letting a timer run out.
//
//   DefinitionBlock ("", "DSDT", 2, "TARWIN", "TIMEALRM", 1)
//   {
//       Scope (\_SB)
//       {
//           Device (TAD0)
//           {
//               Name (_HID, "ACPI000E")
//               // 2030-05-06T07:08:09, no zone.
//               Name (TIME, Buffer (16)
//               {
//                   0xEE, 0x07, 5, 6, 7, 8, 9, 1, 0, 0, 0xFF, 0x07, 0, 0, 0, 0
//               })
//               Name (TMR, Package () { 0xFFFFFFFF, 0xFFFFFFFF })
//               Name (POL, Package () { 0xFFFFFFFF, 0xFFFFFFFF })
//               Name (WST, Package () { 0, 0 })
//               Method (_GCP, 0) { Return (0x07) }
//               Method (_GRT, 0) { Return (TIME) }
//               Method (_SRT, 1)
//               {
//                   If (SizeOf (Arg0) != 16) { Return (0xFFFFFFFF) }
//                   CreateWordField (Arg0, 0, YEAR)
//                   If (YEAR < 1900) { Return (0xFFFFFFFF) }
//                   TIME = Arg0
//                   CreateByteField (TIME, 7, VALD)
//                   VALD = 1
//                   Return (0)
//               }
//               Method (_STV, 2) { If (Arg0 > 1) { Return (1) } TMR [Arg0] = Arg1  Return (0) }
//               Method (_TIV, 1) { Return (DerefOf (TMR [Arg0])) }
//               Method (_STP, 2) { If (Arg0 > 1) { Return (1) } POL [Arg0] = Arg1  Return (0) }
//               Method (_TIP, 1) { Return (DerefOf (POL [Arg0])) }
//               Method (_GWS, 1) { Return (DerefOf (WST [Arg0])) }
//               Method (_CWS, 1) { WST [Arg0] = 0  Return (0) }
//               // What the hardware does when a timer runs out.
//               Method (EXPR, 1)
//               {
//                   WST [Arg0] = 3
//                   TMR [0] = 0xFFFFFFFF
//                   TMR [1] = 0xFFFFFFFF
//               }
//           }
//
//           // A wake timer without a clock behind it.
//           Device (TAD1)
//           {
//               Name (_HID, "ACPI000E")
//               Name (_UID, 1)
//               Method (_GCP, 0) { Return (0x03) }
//           }
//       }
//
//       Scope (\_GPE)
//       {
//           Method (_L18, 0) { \_SB.TAD0.EXPR (0)  Notify (\_SB.TAD0, 0x02) }
//           Method (_L19, 0) { Notify (\_SB.TAD0, 0x80) }
//       }
//   }

private enum ClockMachine {
  static let clock = "\\_SB_.TAD0"
  static let timerOnly = "\\_SB_.TAD1"
  static let timerExpired: UInt8 = 0x18
  static let otherNotification: UInt8 = 0x19
  // 2030-05-06T07:08:09Z
  static let start: Int64 = 1_904_281_689

  static let definitionBlock: [UInt8] = [
    0x44, 0x53, 0x44, 0x54, 0xe8, 0x01, 0x00, 0x00, 0x02, 0x8e, 0x54, 0x41, 0x52, 0x57, 0x49, 0x4e,
    0x54, 0x49, 0x4d, 0x45, 0x41, 0x4c, 0x52, 0x4d, 0x01, 0x00, 0x00, 0x00, 0x49, 0x4e, 0x54, 0x4c,
    0x25, 0x09, 0x20, 0x20, 0x10, 0x45, 0x18, 0x5f, 0x53, 0x42, 0x5f, 0x5b, 0x82, 0x47, 0x15, 0x54,
    0x41, 0x44, 0x30, 0x08, 0x5f, 0x48, 0x49, 0x44, 0x0d, 0x41, 0x43, 0x50, 0x49, 0x30, 0x30, 0x30,
    0x45, 0x00, 0x08, 0x54, 0x49, 0x4d, 0x45, 0x11, 0x13, 0x0a, 0x10, 0xee, 0x07, 0x05, 0x06, 0x07,
    0x08, 0x09, 0x01, 0x00, 0x00, 0xff, 0x07, 0x00, 0x00, 0x00, 0x00, 0x08, 0x54, 0x4d, 0x52, 0x5f,
    0x12, 0x0c, 0x02, 0x0c, 0xff, 0xff, 0xff, 0xff, 0x0c, 0xff, 0xff, 0xff, 0xff, 0x08, 0x50, 0x4f,
    0x4c, 0x5f, 0x12, 0x0c, 0x02, 0x0c, 0xff, 0xff, 0xff, 0xff, 0x0c, 0xff, 0xff, 0xff, 0xff, 0x08,
    0x57, 0x53, 0x54, 0x5f, 0x12, 0x04, 0x02, 0x00, 0x00, 0x14, 0x09, 0x5f, 0x47, 0x43, 0x50, 0x00,
    0xa4, 0x0a, 0x07, 0x14, 0x0b, 0x5f, 0x47, 0x52, 0x54, 0x00, 0xa4, 0x54, 0x49, 0x4d, 0x45, 0x14,
    0x45, 0x04, 0x5f, 0x53, 0x52, 0x54, 0x01, 0xa0, 0x0d, 0x92, 0x93, 0x87, 0x68, 0x0a, 0x10, 0xa4,
    0x0c, 0xff, 0xff, 0xff, 0xff, 0x8b, 0x68, 0x00, 0x59, 0x45, 0x41, 0x52, 0xa0, 0x0f, 0x95, 0x59,
    0x45, 0x41, 0x52, 0x0b, 0x6c, 0x07, 0xa4, 0x0c, 0xff, 0xff, 0xff, 0xff, 0x70, 0x68, 0x54, 0x49,
    0x4d, 0x45, 0x8c, 0x54, 0x49, 0x4d, 0x45, 0x0a, 0x07, 0x56, 0x41, 0x4c, 0x44, 0x70, 0x01, 0x56,
    0x41, 0x4c, 0x44, 0xa4, 0x00, 0x14, 0x18, 0x5f, 0x53, 0x54, 0x56, 0x02, 0xa0, 0x06, 0x94, 0x68,
    0x01, 0xa4, 0x01, 0x70, 0x69, 0x88, 0x54, 0x4d, 0x52, 0x5f, 0x68, 0x00, 0xa4, 0x00, 0x14, 0x0f,
    0x5f, 0x54, 0x49, 0x56, 0x01, 0xa4, 0x83, 0x88, 0x54, 0x4d, 0x52, 0x5f, 0x68, 0x00, 0x14, 0x18,
    0x5f, 0x53, 0x54, 0x50, 0x02, 0xa0, 0x06, 0x94, 0x68, 0x01, 0xa4, 0x01, 0x70, 0x69, 0x88, 0x50,
    0x4f, 0x4c, 0x5f, 0x68, 0x00, 0xa4, 0x00, 0x14, 0x0f, 0x5f, 0x54, 0x49, 0x50, 0x01, 0xa4, 0x83,
    0x88, 0x50, 0x4f, 0x4c, 0x5f, 0x68, 0x00, 0x14, 0x0f, 0x5f, 0x47, 0x57, 0x53, 0x01, 0xa4, 0x83,
    0x88, 0x57, 0x53, 0x54, 0x5f, 0x68, 0x00, 0x14, 0x11, 0x5f, 0x43, 0x57, 0x53, 0x01, 0x70, 0x00,
    0x88, 0x57, 0x53, 0x54, 0x5f, 0x68, 0x00, 0xa4, 0x00, 0x14, 0x2a, 0x45, 0x58, 0x50, 0x52, 0x01,
    0x70, 0x0a, 0x03, 0x88, 0x57, 0x53, 0x54, 0x5f, 0x68, 0x00, 0x70, 0x0c, 0xff, 0xff, 0xff, 0xff,
    0x88, 0x54, 0x4d, 0x52, 0x5f, 0x00, 0x00, 0x70, 0x0c, 0xff, 0xff, 0xff, 0xff, 0x88, 0x54, 0x4d,
    0x52, 0x5f, 0x01, 0x00, 0x5b, 0x82, 0x24, 0x54, 0x41, 0x44, 0x31, 0x08, 0x5f, 0x48, 0x49, 0x44,
    0x0d, 0x41, 0x43, 0x50, 0x49, 0x30, 0x30, 0x30, 0x45, 0x00, 0x08, 0x5f, 0x55, 0x49, 0x44, 0x01,
    0x14, 0x09, 0x5f, 0x47, 0x43, 0x50, 0x00, 0xa4, 0x0a, 0x03, 0x10, 0x3d, 0x5f, 0x47, 0x50, 0x45,
    0x14, 0x23, 0x5f, 0x4c, 0x31, 0x38, 0x00, 0x5c, 0x2f, 0x03, 0x5f, 0x53, 0x42, 0x5f, 0x54, 0x41,
    0x44, 0x30, 0x45, 0x58, 0x50, 0x52, 0x00, 0x86, 0x5c, 0x2e, 0x5f, 0x53, 0x42, 0x5f, 0x54, 0x41,
    0x44, 0x30, 0x0a, 0x02, 0x14, 0x13, 0x5f, 0x4c, 0x31, 0x39, 0x00, 0x86, 0x5c, 0x2e, 0x5f, 0x53,
    0x42, 0x5f, 0x54, 0x41, 0x44, 0x30, 0x0a, 0x80,
  ]
}

/// The clock driver on the control methods the platform's interpreter runs.
final class ClockFirmwareTests: XCTestCase {
  private struct Slot: ClockSlot {
    let methods: ACPINamespaceClockFirmware
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .failure(.invalidRequest("slot has no register range"))
    }
    func ports(_ slot: DeviceSlotHandle) -> Result<ClockPortBlock, DriverError> {
      .failure(.invalidRequest("slot has no port block"))
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
      .success(nil)
    }
    func firmware(_ slot: DeviceSlotHandle) -> Result<any ClockFirmware, DriverError> {
      .success(methods)
    }
  }

  private struct Silent: PowerControl, DriverLog {
    func setPowerState(_ state: NodePowerState) -> Result<Void, DriverError> { .success(()) }
    func setClockEnabled(_ clock: String, _ enabled: Bool) -> Result<Void, DriverError> {
      .success(())
    }
    func setClockRate(_ clock: String, hertz: UInt64) -> Result<Void, DriverError> { .success(()) }
    func setRegulatorEnabled(_ regulator: String, _ enabled: Bool) -> Result<Void, DriverError> {
      .success(())
    }
    func setRegulatorVoltage(_ regulator: String, microvolts: UInt64) -> Result<Void, DriverError> {
      .success(())
    }
    func setResetAsserted(_ reset: String, _ asserted: Bool) -> Result<Void, DriverError> {
      .success(())
    }
    func write(level: DeviceKitLogLevel, category: String, message: String) {}
  }

  private final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    var endpoint: RealTimeClockEndpoint?
    var properties = [String: PropertyValue]()
    init(properties: [String: PropertyValue]) {
      info = NodeInfo(
        id: 9, stableID: StableNodeID(high: 1, low: 2), name: "clock", provider: 1, families: [],
        properties: properties, state: .starting, powerState: .on, driver: nil)
    }
    func node() -> NodeInfo { info }
    func slot() -> DeviceSlotHandle? { DeviceSlotHandle(rawValue: 3) }
    func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
    func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
      .failure(.firmwareMissing(name))
    }
    func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
      .failure(.invalidRequest("a clock publishes nothing"))
    }
    func unpublish(child: NodeHandle) {}
    func setProperty(key: String, value: PropertyValue) { properties[key] = value }
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      endpoint = implementation as? RealTimeClockEndpoint
      return .success(FamilyEndpoint(rawValue: 6)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      .failure(.invalidRequest("a clock uses no family"))
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { Silent() }
    func log() -> any DriverLog { Silent() }
  }

  private func integer(_ platform: ACPIPlatform, _ method: String, _ timer: UInt64) -> UInt64? {
    guard
      case .success(.integer(let value)) = platform.namespace.evaluate(
        ClockMachine.clock + "." + method, arguments: [.integer(timer)])
    else { return nil }
    return value
  }

  func testFirmwaresClockIsFoundSetAndReadThroughItsControlMethods() throws {
    let platform = try ACPIPlatform.make(definitionBlocks: [ClockMachine.definitionBlock]).get()
    XCTAssertEqual(
      Set(platform.firmwareClocks.map(\.path)), [ClockMachine.clock, ClockMachine.timerOnly])
    var clock = try ACPITimeAlarmClock(firmware: platform.clockFirmware(of: ClockMachine.clock))
    XCTAssertEqual(try clock.now().get().seconds, ClockMachine.start)
    let later = CivilTime(year: 2041, month: 12, day: 31, hour: 23, minute: 59, second: 59)!
    try clock.set(XCTUnwrap(WallClockTime(seconds: later.unixSeconds))).get()
    XCTAssertEqual(try clock.now().get().seconds, later.unixSeconds)
    // The buffer firmware holds is the one ACPI defines: another reader of
    // the namespace sees the same time, as UTC.
    guard
      case .success(.buffer(let held)) = platform.namespace.evaluate(ClockMachine.clock + "._GRT")
    else { return XCTFail("firmware holds no time") }
    XCTAssertEqual(Int(held[0]) | Int(held[1]) << 8, 2041)
    XCTAssertEqual(Array(held[2...6]), [12, 31, 23, 59, 59])
    XCTAssertEqual(Array(held[10...12]), [0, 0, 0])

    // A device with timers and no time is not a clock.
    XCTAssertThrowsError(
      try ACPITimeAlarmClock(firmware: platform.clockFirmware(of: ClockMachine.timerOnly)))
  }

  func testAnAlarmIsProgrammedIntoFirmwaresTimersAndItsNotificationReachesTheTimeService()
    async throws
  {
    let platform = try ACPIPlatform.make(definitionBlocks: [ClockMachine.definitionBlock]).get()
    let node = try XCTUnwrap(platform.inventory.node(at: ClockMachine.clock))
    let methods = platform.clockFirmware(of: node.path)
    let manager = Manager(properties: node.matchViews.first ?? [:])
    let driver = RealTimeClockDeviceDriver(slot: Slot(methods: methods), port: 1, key: 2)
    XCTAssertTrue(
      RealTimeClockDeviceDriver.manifestEntry.matchDictionaries.contains {
        platform.inventory.candidates(for: $0).contains { $0.node.path == node.path }
      })
    guard case .accept = await driver.probe(node: manager.info) else {
      return XCTFail("the driver declined firmware's clock")
    }
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let clock = try XCTUnwrap(manager.endpoint)
    XCTAssertEqual(manager.properties["power.wakeCapable"], .bool(true))
    let calls = Mutex(0)
    clock.setAlarmHandler { calls.withLock { $0 += 1 } }

    try clock.setAlarm(atSeconds: ClockMachine.start + 3600).get()
    // Both timers count down the same hour, and one that runs out on the
    // other power source wakes as soon as its own is back.
    for timer in 0..<2 as Range<UInt64> {
      XCTAssertEqual(integer(platform, "_TIV", timer), 3600)
      XCTAssertEqual(integer(platform, "_TIP", timer), 0)
    }

    func raise(_ event: UInt8) throws {
      let handler = try XCTUnwrap(platform.eventHandler(event))
      let outcome = platform.run(handler)
      XCTAssertNil(outcome.error)
      for change in outcome.changes {
        if let value = methods.notification(in: change) { driver.firmwareNotified(value) }
      }
    }
    try raise(ClockMachine.otherNotification)
    XCTAssertEqual(calls.withLock { $0 }, 0)
    try raise(ClockMachine.timerExpired)
    XCTAssertEqual(calls.withLock { $0 }, 1)
    // The expired status is cleared, so the machine can sleep again.
    XCTAssertEqual(integer(platform, "_GWS", 0), 0)
    XCTAssertEqual(integer(platform, "_TIV", 0), 0xffff_ffff)

    try clock.setAlarm(atSeconds: ClockMachine.start + 60).get()
    try clock.cancelAlarm().get()
    XCTAssertEqual(integer(platform, "_TIV", 0), 0xffff_ffff)
    XCTAssertEqual(integer(platform, "_TIV", 1), 0xffff_ffff)
  }
}
