import ACPIPowerDevices
import PlatformDevices
import Synchronization
import TarwinDeviceKit
import UsbTypeC
import UsbTypeCFirmware
import UsbTypeCSimulation
import XCTest

extension SimulatedPolicyManager: UCSIMailboxMemory {}

/// The driver process around one controller's driver.
final class Environment: UsbTypeCEnvironment, @unchecked Sendable {
  var mailboxes: [DeviceSlotHandle: any UCSIMailbox] = [:]
  var changes = 0
  var deadline: UInt64?
  var clock: UInt64 = 1_000_000

  func mailbox(_ slot: DeviceSlotHandle) -> Result<any UCSIMailbox, DriverError> {
    mailboxes[slot].map { .success($0) } ?? .failure(.invalidRequest("slot has no mailbox"))
  }
  func timestampNanoseconds() -> UInt64 { clock }
  func signalChange(_ slot: DeviceSlotHandle) { changes += 1 }
  func setDeadline(_ slot: DeviceSlotHandle, nanoseconds: UInt64?) { deadline = nanoseconds }
}

struct Silent: PowerControl {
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
}

final class Log: DriverLog, @unchecked Sendable {
  var errors = 0
  func write(level: DeviceKitLogLevel, category: String, message: String) {
    if level == .error { errors += 1 }
  }
}

/// The manager's side of the driver's bootstrap channel.
final class Manager: DriverContextBackend, @unchecked Sendable {
  let info: NodeInfo
  var hasSlot = true
  var registered: [String: any Sendable] = [:]
  var refuseRegistration = false
  let journal = Log()

  init(id: UInt64 = 7, properties: [String: PropertyValue] = ["acpi.hid": .string("PNP0CA0")]) {
    info = NodeInfo(
      id: id, stableID: StableNodeID(high: 1, low: id), name: "acpi", provider: 1, families: [],
      properties: properties, state: .starting, powerState: .on, driver: nil)
  }
  var slotHandle: DeviceSlotHandle { DeviceSlotHandle(rawValue: info.id)! }
  func node() -> NodeInfo { info }
  func slot() -> DeviceSlotHandle? { hasSlot ? slotHandle : nil }
  func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
  func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
    .failure(.firmwareMissing(name))
  }
  func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
    .failure(.invalidRequest("the device has no children"))
  }
  func unpublish(child: NodeHandle) {}
  func setProperty(key: String, value: PropertyValue) {}
  func register(
    family: String, node: NodeHandle, implementation: any Sendable
  ) -> Result<FamilyEndpoint, DriverError> {
    guard !refuseRegistration, node.rawValue == info.id else {
      return .failure(.invalidRequest("not this node"))
    }
    registered[family] = implementation
    return .success(FamilyEndpoint(rawValue: node.rawValue)!)
  }
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
    .failure(.invalidRequest("the device uses no family"))
  }
  func declareDependency(on: NodeHandle, kind: DependencyKind) {}
  func power() -> any PowerControl { Silent() }
  func log() -> any DriverLog { journal }
}

/// Power Delivery objects as a charger sends them.
enum Offer {
  static func fixed(_ millivolts: UInt32, _ milliamperes: UInt32) -> UInt32 {
    (millivolts / 50) << 10 | milliamperes / 10
  }
  static func programmable(_ low: UInt32, _ high: UInt32, _ milliamperes: UInt32) -> UInt32 {
    3 << 30 | (high / 100) << 17 | (low / 100) << 8 | milliamperes / 50
  }
  /// A request for the fixed offer at `position` (from one).
  static func request(_ position: UInt32, _ milliamperes: UInt32) -> UInt32 {
    position << 28 | (milliamperes / 10) << 10 | milliamperes / 10
  }
}

extension SimulatedPartner {
  /// A 65 W charger with a 5 A cable.
  static var charger: SimulatedPartner {
    var partner = SimulatedPartner()
    partner.type = 1
    partner.usb = false
    partner.sourceCapabilities = [
      Offer.fixed(5000, 3000), Offer.fixed(9000, 3000), Offer.fixed(20000, 3250),
      Offer.programmable(3300, 21000, 3000),
    ]
    partner.request = Offer.request(3, 3250)
    // 480 Mb/s, 5 A, a passive cable with Type-C plugs that carries power.
    partner.cable = [0x82, 0x07, 100, 0x11, 0]
    return partner
  }
  /// A dock: a USB device with DisplayPort that the port powers.
  static var dock: SimulatedPartner {
    var partner = SimulatedPartner()
    partner.type = 2
    partner.portIsSource = true
    partner.request = Offer.request(1, 900)
    partner.modes = [(UsbTypeCAlternateMode.displayPort, 0x0c05), (0x8087, 1), (0x413c, 7)]
    partner.cable = [0x2b, 0x00, 60, 0x33, 0]
    return partner
  }
}

/// One controller, its simulated policy manager and its driver.
final class Bench {
  let ppm: SimulatedPolicyManager
  let environment = Environment()
  let node = Manager()
  let driver: UCSIDriver

  init(ports: Int = 2, features: UInt32 = 0x3c, limits: UCSILimits = UCSILimits()) {
    var made = [SimulatedPort](repeating: SimulatedPort(), count: ports)
    for index in made.indices {
      made[index].sourceCapabilities = [Offer.fixed(5000, 900)]
      made[index].modes = [(UsbTypeCAlternateMode.displayPort, 0x1c46), (0x8087, 1)]
    }
    ppm = SimulatedPolicyManager(ports: made, features: features)
    environment.mailboxes[node.slotHandle] = ppm
    driver = UCSIDriver(environment: environment, limits: limits)
  }

  /// Starts the driver and lets the controller come up.
  @discardableResult
  func start(settling: Bool = true) async throws -> UCSIController {
    try await driver.start(context: DriverContext(backend: node), restart: nil).get()
    if settling { settle() }
    return try XCTUnwrap(driver.controller)
  }

  /// Hands the driver what the policy manager notified. Whether anything
  /// was.
  @discardableResult
  func deliver() -> Bool {
    var any = false
    while ppm.takeNotification() {
      driver.notified(UCSI.notification)
      any = true
    }
    return any
  }

  /// Runs notifications and the driver's deadlines until neither is left.
  func settle() {
    var rounds = 0
    while rounds < 100_000 {
      rounds += 1
      if deliver() { continue }
      guard let deadline = environment.deadline else { return }
      environment.deadline = nil
      environment.clock = max(environment.clock, deadline)
      driver.deadlinePassed()
    }
    XCTFail("the controller never came to rest")
  }

  func port(_ index: Int) throws -> UsbTypeCPort {
    try XCTUnwrap(driver.controller).reading(port: index).get().reading
  }
  func generation(_ index: Int) throws -> UInt64 {
    try XCTUnwrap(driver.controller).reading(port: index).get().generation
  }
}

func refused<Success>(
  _ result: Result<Success, DriverError>, file: StaticString = #filePath, line: UInt = #line
) {
  if case .success = result { XCTFail("was not refused", file: file, line: line) }
}
