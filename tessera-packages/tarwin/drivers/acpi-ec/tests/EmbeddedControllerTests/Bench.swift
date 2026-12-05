import EmbeddedController
import EmbeddedControllerSimulation
import TarwinDeviceKit
import XCTest

/// The kernel's side of the event line: masked from delivery to completion.
final class Line: InterruptSourceBackend, @unchecked Sendable {
  var bound: (port: UInt64, key: UInt64)?
  var completions = 0
  var masked = false
  func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    bound = (port, key)
    return .success(())
  }
  func complete() -> Result<Void, DriverError> {
    completions += 1
    masked = false
    return .success(())
  }
  func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
    .success(())
  }
}

/// The driver process around the driver.
final class Environment: ECDriverEnvironment, @unchecked Sendable {
  let model: SimulatedEmbeddedController
  var line: Line? = Line()
  var registerBlock: ECRegisterBlock?
  var shared = false
  var signals = 0
  var locks = 0
  var held = false
  /// Port accesses made without the firmware lock while it was required.
  var unlocked = 0
  var refuseLock = false
  /// The interval each `schedulePoll` asked for, in order; nil is a cancel.
  var polls: [UInt32?] = []

  init(model: SimulatedEmbeddedController) { self.model = model }

  /// The ports as the slot grants them; with a shared controller every
  /// access is checked for the lock.
  struct Ports: ECPortBackend {
    let environment: Environment
    func load8(port: UInt16) -> Result<UInt8, DriverError> {
      if environment.shared, !environment.held { environment.unlocked += 1 }
      return environment.model.load8(port: port)
    }
    func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
      if environment.shared, !environment.held { environment.unlocked += 1 }
      return environment.model.store8(port: port, value: value)
    }
  }

  func registers(_ slot: DeviceSlotHandle) -> Result<ECRegisterBlock, DriverError> {
    if let registerBlock { return .success(registerBlock) }
    return .success(
      ECRegisterBlock(
        ports: Ports(environment: self), dataPort: 0x62, commandPort: 0x66,
        sharedWithFirmware: shared))
  }
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
    .success(line.map { InterruptSource(interrupt: InterruptHandle(rawValue: 7)!, backend: $0) })
  }
  func delay() -> any ECDelay { model }
  func acquireFirmwareLock(_ slot: DeviceSlotHandle) -> Result<Void, DriverError> {
    if refuseLock { return .failure(.deviceNotResponding) }
    precondition(!held)
    held = true
    locks += 1
    return .success(())
  }
  func releaseFirmwareLock(_ slot: DeviceSlotHandle) {
    precondition(held)
    held = false
  }
  func schedulePoll(afterMilliseconds: UInt32?) { polls.append(afterMilliseconds) }
  func signalQueries() { signals += 1 }
}

/// The simulated controller behind two memory-mapped byte registers: data
/// at offset zero, status/command at offset four.
struct ECModelMemoryRegisters: MmioRegisterBackend {
  let model: SimulatedEmbeddedController
  let byteCount: UInt64 = 8

  private func port(_ offset: UInt64) -> UInt16? {
    offset == 0 ? 0x62 : offset == 4 ? 0x66 : nil
  }

  func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering)
    -> Result<UInt64, DriverError>
  {
    guard width == .u8, ordering == .ordered, let port = port(offset) else {
      return .failure(.invalidRequest("not the controller's byte register"))
    }
    return model.load8(port: port).map { UInt64($0) }
  }

  func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
    -> Result<Void, DriverError>
  {
    guard width == .u8, ordering == .ordered, value <= 0xff, let port = port(offset) else {
      return .failure(.invalidRequest("not the controller's byte register"))
    }
    return model.store8(port: port, value: UInt8(value))
  }
}

struct Silent: PowerControl, DriverLog {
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

/// The manager's side of the bootstrap channel.
final class Manager: DriverContextBackend, @unchecked Sendable {
  let info: NodeInfo
  var hasSlot = true
  var properties = [String: PropertyValue]()
  var registered: [String: any Sendable] = [:]
  var refuseRegistration = false

  init(properties: [String: PropertyValue] = ["acpi.hid": .string("PNP0C09")]) {
    info = NodeInfo(
      id: 9, stableID: StableNodeID(high: 1, low: 2), name: "ec", provider: 1, families: [],
      properties: properties, state: .starting, powerState: .on, driver: nil)
  }
  func node() -> NodeInfo { info }
  func slot() -> DeviceSlotHandle? { hasSlot ? DeviceSlotHandle(rawValue: 3) : nil }
  func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
  func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
    .failure(.firmwareMissing(name))
  }
  func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
    .failure(.invalidRequest("the controller has no children"))
  }
  func unpublish(child: NodeHandle) {}
  func setProperty(key: String, value: PropertyValue) { properties[key] = value }
  func register(
    family: String, node: NodeHandle, implementation: any Sendable
  ) -> Result<FamilyEndpoint, DriverError> {
    guard !refuseRegistration, node.rawValue == info.id,
      implementation is any EmbeddedControllerEndpoint
    else { return .failure(.invalidRequest("not this node's controller")) }
    registered[family] = implementation
    return .success(FamilyEndpoint(rawValue: node.rawValue)!)
  }
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
    .failure(.invalidRequest("the controller uses no family"))
  }
  func declareDependency(on: NodeHandle, kind: DependencyKind) {}
  func power() -> any PowerControl { Silent() }
  func log() -> any DriverLog { Silent() }

  var endpoint: (any EmbeddedControllerEndpoint)? {
    registered[EmbeddedControllerFamily.familyName] as? any EmbeddedControllerEndpoint
  }
}

/// A started driver on a model, with the kernel's delivery of the line.
struct Bench {
  let model: SimulatedEmbeddedController
  let environment: Environment
  let manager = Manager()
  let driver: EmbeddedControllerDriver
  private var seenEdges = 0

  init(model: SimulatedEmbeddedController = SimulatedEmbeddedController()) {
    self.model = model
    environment = Environment(model: model)
    driver = EmbeddedControllerDriver(environment: environment, port: 5, key: 77)
  }

  func start() async throws {
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
  }

  var endpoint: any EmbeddedControllerEndpoint {
    get throws { try XCTUnwrap(manager.endpoint) }
  }

  /// Delivers the line as the kernel does: once per pull while unmasked,
  /// and never again before the driver completes. Whether it delivered.
  @discardableResult
  mutating func deliver() -> Bool {
    guard let line = environment.line, line.bound != nil, !line.masked,
      model.edges > seenEdges
    else { return false }
    seenEdges = model.edges
    line.masked = true
    driver.interruptDelivered()
    return true
  }
}
