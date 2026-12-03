import ACPIPowerDevices
import ACPIPowerFirmware
import ACPIThermalDevices
import ACPIThermalFirmware
import PlatformDevices
import Synchronization
import TarwinDeviceKit
import XCTest

/// Control methods that count how often they are evaluated.
struct Counted: ACPIDeviceMethods {
  let inner: any ACPIDeviceMethods
  let counter: Counter
  final class Counter: Sendable {
    let value = Atomic<Int>(0)
  }
  func defines(_ method: String) -> Bool { inner.defines(method) }
  func evaluate(_ method: String, _ arguments: [UInt64]) -> Result<ACPIObject, DriverError> {
    counter.value.add(1, ordering: .relaxed)
    return inner.evaluate(method, arguments)
  }
}

/// Control methods a test writes out, for what no well-formed firmware
/// table says.
final class Scripted: ACPIDeviceMethods, @unchecked Sendable {
  var objects: [String: Result<ACPIObject, DriverError>]
  var calls: [(method: String, arguments: [UInt64])] = []
  init(_ objects: [String: Result<ACPIObject, DriverError>]) { self.objects = objects }
  func defines(_ method: String) -> Bool { objects[method] != nil }
  func evaluate(_ method: String, _ arguments: [UInt64]) -> Result<ACPIObject, DriverError> {
    calls.append((method, arguments))
    return objects[method] ?? .failure(.unsupported(method))
  }
  /// What `method` was last called with.
  func last(_ method: String) -> [UInt64]? { calls.last { $0.method == method }?.arguments }
}

/// The driver process around the drivers of one machine.
final class Environment: ACPIThermalEnvironment, @unchecked Sendable {
  var methods: [NodeHandle: any ACPIDeviceMethods] = [:]
  var changes: [NodeHandle: Int] = [:]
  /// The poll each node last asked for; nil once withdrawn.
  var polls: [NodeHandle: UInt32] = [:]
  var pollRequests = 0
  var clock: UInt64 = 1000

  func methods(_ node: NodeHandle) -> Result<any ACPIDeviceMethods, DriverError> {
    methods[node].map { .success($0) } ?? .failure(.invalidRequest("node has no firmware"))
  }
  func timestampNanoseconds() -> UInt64 {
    clock += 1000
    return clock
  }
  func signalChange(_ node: NodeHandle) { changes[node, default: 0] += 1 }
  func schedulePoll(_ node: NodeHandle, afterMilliseconds: UInt32?) {
    pollRequests += 1
    polls[node] = afterMilliseconds
  }
}

/// The node's power, as the manager is asked to set it.
final class Power: PowerControl, @unchecked Sendable {
  var states: [NodePowerState] = []
  var refuse = false
  func setPowerState(_ state: NodePowerState) -> Result<Void, DriverError> {
    guard !refuse else { return .failure(.hardware(1, "no power")) }
    states.append(state)
    return .success(())
  }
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

/// The manager's side of one driver's bootstrap channel.
final class Manager: DriverContextBackend, @unchecked Sendable {
  let info: NodeInfo
  var registered: [String: any Sendable] = [:]
  var refuseRegistration = false
  let journal = Log()
  let supply = Power()

  init(id: UInt64, properties: [String: PropertyValue]) {
    info = NodeInfo(
      id: id, stableID: StableNodeID(high: 1, low: id), name: "acpi", provider: 1, families: [],
      properties: properties, state: .starting, powerState: .on, driver: nil)
  }
  var handle: NodeHandle { NodeHandle(rawValue: info.id)! }
  var context: DriverContext { DriverContext(backend: self) }
  func node() -> NodeInfo { info }
  /// A thermal zone is not a device: nothing here has a slot.
  func slot() -> DeviceSlotHandle? { nil }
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
  func power() -> any PowerControl { supply }
  func log() -> any DriverLog { journal }
}

/// The machine: its firmware run by the platform's interpreter, the
/// drivers started on what the platform finds, and the cooling between
/// them as the platform process keeps it.
final class Machine {
  let platform: ACPIPlatform
  let environment = Environment()
  var routes = ACPINotificationRoutes()
  var cooling = ACPIThermalCooling()
  var managers: [String: Manager] = [:]
  var counters: [String: Counted.Counter] = [:]
  var zones: [String: ACPIThermalZoneDriver] = [:]
  private var nextID: UInt64 = 10

  init() throws {
    platform = try ACPIPlatform.make(definitionBlocks: [Desktop.definitionBlock]).get()
  }

  subscript(_ place: Desktop.Hardware) -> UInt64 {
    get {
      guard
        case .success(.integer(let value)) = platform.namespace.evaluate(
          "\\_SB_.PEEK", arguments: [.integer(place.rawValue)])
      else { return .max }
      return value
    }
    set {
      _ = platform.namespace.evaluate(
        "\\_SB_.POKE", arguments: [.integer(place.rawValue), .integer(newValue)])
    }
  }

  func degrees(_ celsius: Int) { self[.temperature] = Desktop.tenthsOfKelvin(celsius) }

  /// The manager of the node the platform process publishes for `path`.
  func manager(_ path: String) throws -> Manager {
    if let made = managers[path] { return made }
    let properties: [String: PropertyValue]
    if let zone = platform.thermalZones.first(where: { $0.path == path }) {
      properties = zone.description.properties
    } else {
      // The manager offers a driver the node in the view its dictionary
      // matched: the most specific identity.
      properties = try XCTUnwrap(platform.inventory.node(at: path)).matchViews.first ?? [:]
    }
    let manager = Manager(id: nextID, properties: properties)
    nextID += 1
    managers[path] = manager
    let counter = Counted.Counter()
    counters[path] = counter
    environment.methods[manager.handle] = Counted(
      inner: platform.methods(of: path), counter: counter)
    return manager
  }

  func zone(_ path: String = Desktop.processor) async throws -> ACPIThermalZoneDriver {
    let driver = ACPIThermalZoneDriver(environment: environment)
    try await driver.start(context: manager(path).context, restart: nil).get()
    routes.attach(path, driver)
    zones[path] = driver
    return driver
  }

  func fan(_ path: String) async throws -> ACPIFanDriver {
    let driver = ACPIFanDriver(environment: environment)
    try await driver.start(context: manager(path).context, restart: nil).get()
    routes.attach(path, driver)
    return driver
  }

  /// Raises a general-purpose event: firmware's handler runs and what it
  /// notified goes to the drivers. What no driver took.
  @discardableResult
  func raise(_ event: Desktop.Event) throws -> [PlatformChange] {
    let handler = try XCTUnwrap(platform.eventHandler(event.rawValue))
    let outcome = platform.run(handler)
    XCTAssertNil(outcome.error)
    return routes.deliver(outcome.changes)
  }

  /// What the platform process does when a zone signals a change: carries
  /// what the zone asks to the fans.
  @discardableResult
  func settle(_ path: String = Desktop.processor) throws -> [ACPIThermalCooling.Failure] {
    let reading = try XCTUnwrap(zones[path]).reading().get().reading
    return cooling.update(zone: path, cooling: reading.cooling)
  }

  func evaluations(_ path: String) -> Int {
    counters[path]?.value.load(ordering: .relaxed) ?? 0
  }
  func changes(_ path: String) -> Int {
    managers[path].flatMap { environment.changes[$0.handle] } ?? 0
  }
  func poll(_ path: String) -> UInt32? { managers[path].flatMap { environment.polls[$0.handle] } }
}

func refused<Success>(
  _ result: Result<Success, DriverError>, file: StaticString = #filePath, line: UInt = #line
) {
  if case .success = result { XCTFail("was not refused", file: file, line: line) }
}

/// Millidegrees Celsius of what `Desktop.tenthsOfKelvin` gives firmware
/// for `degrees`: a tenth of a kelvin cannot say a whole degree exactly.
func celsius(_ degrees: Int) -> Int { degrees * 1000 + 50 }
