import PinctrlSingle
import PinctrlSingleSimulation
import PlatformServices
import Synchronization
import TarwinDeviceKit
import XCTest

final class Environment: PinctrlSingleEnvironment, @unchecked Sendable {
  let model: SimulatedPinctrlSingle
  var described: Result<PinctrlSingleDescription, DriverError>
  init(model: SimulatedPinctrlSingle, description: PinctrlSingleDescription) {
    self.model = model
    described = .success(description)
  }
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
    .success(model)
  }
  func description(_ slot: DeviceSlotHandle) -> Result<PinctrlSingleDescription, DriverError> {
    described
  }
}

final class Log: PowerControl, DriverLog, @unchecked Sendable {
  var lines: [String] = []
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
  func write(level: DeviceKitLogLevel, category: String, message: String) {
    lines.append(message)
  }
}

final class Manager: DriverContextBackend, @unchecked Sendable {
  let info: NodeInfo
  let journal = Log()
  var hasSlot = true
  var refuseRegistration = false
  var properties = [String: PropertyValue]()
  var registered: (family: String, node: NodeHandle, controller: any PinController)?

  init(properties: [String: PropertyValue]) { info = Self.node(properties) }
  static func node(_ properties: [String: PropertyValue]) -> NodeInfo {
    NodeInfo(
      id: 6, stableID: StableNodeID(high: 1, low: 2), name: "pinmux", provider: 1,
      families: [], properties: properties, state: .starting, powerState: .on, driver: nil)
  }
  func node() -> NodeInfo { info }
  func slot() -> DeviceSlotHandle? { hasSlot ? DeviceSlotHandle(rawValue: 3) : nil }
  func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
  func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
    .failure(.firmwareMissing(name))
  }
  func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
    .failure(.invalidRequest("the driver publishes no children"))
  }
  func unpublish(child: NodeHandle) {}
  func setProperty(key: String, value: PropertyValue) { properties[key] = value }
  func register(
    family: String, node: NodeHandle, implementation: any Sendable
  ) -> Result<FamilyEndpoint, DriverError> {
    guard !refuseRegistration, node.rawValue == info.id,
      let controller = implementation as? any PinController
    else { return .failure(.invalidRequest("not the controller's node")) }
    registered = (family, node, controller)
    return .success(FamilyEndpoint(rawValue: node.rawValue)!)
  }
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
    .failure(.unsupported("the controller uses no family"))
  }
  func declareDependency(on: NodeHandle, kind: DependencyKind) {}
  func power() -> any PowerControl { journal }
  func log() -> any DriverLog { journal }
}

/// The driver on the register model, with the manager's side recorded.
struct Bench {
  let model: SimulatedPinctrlSingle
  let environment: Environment
  let manager: Manager
  let driver: PinctrlSingleDriver

  init(
    _ description: PinctrlSingleDescription, registers: Int = 64, reset: UInt32 = 0,
    compatible: String = "pinctrl-single"
  ) {
    model = SimulatedPinctrlSingle(
      registers: registers, width: Int(description.registerWidth), reset: reset)
    environment = Environment(model: model, description: description)
    manager = Manager(properties: ["dt.compatible": .string(compatible)])
    driver = PinctrlSingleDriver(environment: environment)
  }
  func start() async -> Result<Void, DriverError> {
    await driver.start(context: DriverContext(backend: manager), restart: nil)
  }
  var pins: any PinController {
    get throws { try XCTUnwrap(manager.registered?.controller) }
  }
}

func state(
  _ name: String, _ handle: UInt32?, _ entries: [(UInt32, UInt32)]
) -> PinctrlSingleState {
  PinctrlSingleState(
    name: name, phandle: handle,
    entries: entries.map { PinctrlSingleEntry(offset: $0.0, value: $0.1) })
}

func assertRefused<Value>(
  _ result: Result<Value, DriverError>, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .failure(.invalidRequest) = result else {
    return XCTFail("not refused as an invalid request: \(result)", file: file, line: line)
  }
}

func assertUnsupported<Value>(
  _ result: Result<Value, DriverError>, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .failure(.unsupported) = result else {
    return XCTFail("not refused as unsupported: \(result)", file: file, line: line)
  }
}
