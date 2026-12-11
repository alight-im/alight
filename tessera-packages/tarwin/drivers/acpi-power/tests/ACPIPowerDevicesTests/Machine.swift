import ACPIPowerDevices
import ACPIPowerFirmware
import HIDInput
import PlatformDevices
import Synchronization
import TarwinDeviceKit
import TarwinIPC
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
  func evaluateObjects(_ method: String, _ arguments: [ACPIObject]) -> Result<ACPIObject, DriverError> {
    counter.value.add(1, ordering: .relaxed)
    return inner.evaluateObjects(method, arguments)
  }
}

/// Control methods a test writes out, for what no well-formed firmware
/// table says.
final class Scripted: ACPIDeviceMethods, @unchecked Sendable {
  var objects: [String: Result<ACPIObject, DriverError>]
  var calls: [(method: String, arguments: [UInt64])] = []
  var objectCalls: [(method: String, arguments: [ACPIObject])] = []
  var sequence: [String] = []
  init(_ objects: [String: Result<ACPIObject, DriverError>]) { self.objects = objects }
  func defines(_ method: String) -> Bool { objects[method] != nil }
  func evaluate(_ method: String, _ arguments: [UInt64]) -> Result<ACPIObject, DriverError> {
    sequence.append(method)
    calls.append((method, arguments))
    return objects[method] ?? .failure(.unsupported(method))
  }
  func evaluateObjects(_ method: String, _ arguments: [ACPIObject]) -> Result<ACPIObject, DriverError> {
    sequence.append(method)
    objectCalls.append((method, arguments))
    return objects[method] ?? .failure(.unsupported(method))
  }
}

/// An Input ring and both of its ends.
final class RingMemory: @unchecked Sendable {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  let count: UInt32
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init(count: UInt32 = 64) {
    self.count = count
    let bytes = max(Int(RingFormat.records) + 2 * Int(count) * 64, 8192)
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(64, ordering: .relaxed)
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
  func writer(device: UInt16) -> InputReportWriter {
    InputReportWriter(
      ring: RingEndpoint(fresh: view, completion: false, producer: true)!, count: count,
      stride: 64, device: device)
  }
  func consumer() -> RingEndpoint { RingEndpoint(fresh: view, completion: false, producer: false)! }
}

/// What the input service sees of one device: its ring, read to the end.
struct Listener: ~Copyable {
  let memory: RingMemory
  var consumer: RingEndpoint
  var reader = InputReportReader(stride: 64)
  init(count: UInt32 = 64) {
    memory = RingMemory(count: count)
    consumer = memory.consumer()
  }
  mutating func events() -> [InputEvent] {
    var seen: [InputEvent] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) {
      if let event = reader.accept(record) { seen.append(event) }
    }
    return seen
  }
}

/// The driver process around the drivers of one machine.
final class Environment: ACPIPowerEnvironment, ACPIButtonEnvironment, @unchecked Sendable {
  var methods: [DeviceSlotHandle: any ACPIDeviceMethods] = [:]
  var rings: [DeviceSlotHandle: RingMemory] = [:]
  var changes: [DeviceSlotHandle: Int] = [:]
  var inputSignals: [DeviceSlotHandle: Int] = [:]
  var clock: UInt64 = 1000

  func methods(_ slot: DeviceSlotHandle) -> Result<any ACPIDeviceMethods, DriverError> {
    methods[slot].map { .success($0) } ?? .failure(.invalidRequest("slot grants no firmware"))
  }
  func timestampNanoseconds() -> UInt64 {
    clock += 1000
    return clock
  }
  func signalChange(_ slot: DeviceSlotHandle) { changes[slot, default: 0] += 1 }
  func inputStream(_ slot: DeviceSlotHandle) throws(DriverError) -> InputReportWriter {
    guard let ring = rings[slot] else { throw .outOfMemory }
    return ring.writer(device: UInt16(truncatingIfNeeded: slot.rawValue))
  }
  func signalInput(_ slot: DeviceSlotHandle) { inputSignals[slot, default: 0] += 1 }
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

/// The manager's side of one driver's bootstrap channel.
final class Manager: DriverContextBackend, @unchecked Sendable {
  let info: NodeInfo
  var hasSlot = true
  var properties = [String: PropertyValue]()
  var registered: [String: any Sendable] = [:]
  var refuseRegistration = false
  let journal = Log()

  init(id: UInt64, properties: [String: PropertyValue]) {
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
  func setProperty(key: String, value: PropertyValue) { properties[key] = value }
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

/// The laptop: its firmware run by the platform's interpreter, and the
/// drivers started on the nodes the platform enumerates.
final class Machine {
  let platform: ACPIPlatform
  let environment = Environment()
  var routes = ACPINotificationRoutes()
  var managers: [String: Manager] = [:]
  var counters: [String: Counted.Counter] = [:]
  private var nextID: UInt64 = 10

  init() throws {
    platform = try ACPIPlatform.make(definitionBlocks: [Laptop.definitionBlock]).get()
  }

  subscript(_ place: Laptop.Hardware) -> UInt64 {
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

  /// The manager for the node at `path`, with the slot its driver gets.
  func manager(_ path: String) throws -> Manager {
    if let made = managers[path] { return made }
    let node = try XCTUnwrap(platform.inventory.node(at: path))
    // The manager offers a driver the node in the view its dictionary
    // matched: the most specific identity.
    let manager = Manager(id: nextID, properties: node.matchViews.first ?? [:])
    nextID += 1
    managers[path] = manager
    let counter = Counted.Counter()
    counters[path] = counter
    environment.methods[manager.slotHandle] = Counted(
      inner: platform.methods(of: path), counter: counter)
    return manager
  }

  func slot(_ path: String) throws -> DeviceSlotHandle { try manager(path).slotHandle }

  @discardableResult
  func start<Unit: ACPIPowerUnit>(_ driver: ACPIPowerDriver<Unit>, at path: String) async throws
    -> Unit
  {
    let manager = try manager(path)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    routes.attach(path, driver)
    return try XCTUnwrap(driver.unit)
  }

  func battery(_ path: String = Laptop.battery) async throws -> ACPIBatteryDriver {
    let driver = ACPIBatteryDriver(environment: environment)
    try await start(driver, at: path)
    return driver
  }

  /// Raises a general-purpose event: firmware's handler runs and what it
  /// notified goes to the drivers. What no driver took.
  @discardableResult
  func raise(_ event: Laptop.Event) throws -> [PlatformChange] {
    let handler = try XCTUnwrap(platform.eventHandler(event.rawValue))
    let outcome = platform.run(handler)
    XCTAssertNil(outcome.error)
    return routes.deliver(outcome.changes)
  }

  func evaluations(_ path: String) -> Int {
    counters[path]?.value.load(ordering: .relaxed) ?? 0
  }
  func changes(_ path: String) -> Int {
    managers[path].flatMap { environment.changes[$0.slotHandle] } ?? 0
  }
}

func refused<Success>(
  _ result: Result<Success, DriverError>, file: StaticString = #filePath, line: UInt = #line
) {
  if case .success = result { XCTFail("was not refused", file: file, line: line) }
}
