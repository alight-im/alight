import PlatformServices
import SCMI
import SCMISimulation
import Synchronization
import TarwinDeviceKit
import XCTest

/// The kernel's side of the platform's completion interrupt: completing
/// unmasks it, which is the model's line going down.
final class Line: InterruptSourceBackend, @unchecked Sendable {
  let model: SimulatedSCMIPlatform
  let events: Bool
  var bound: (port: UInt64, key: UInt64)?
  var completions = 0
  init(_ model: SimulatedSCMIPlatform, events: Bool = false) {
    self.model = model
    self.events = events
  }
  func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    bound = (port, key)
    return .success(())
  }
  func complete() -> Result<Void, DriverError> {
    completions += 1
    if events { model.completeEventInterrupt() } else { model.completeInterrupt() }
    return .success(())
  }
  func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
    .success(())
  }
}

/// The driver's process against the model: time passes on the model's
/// clock, and the interrupt is the model's line.
final class Environment: SCMIEnvironment, @unchecked Sendable {
  let model: SimulatedSCMIPlatform
  let line: Line
  let eventLine: Line
  var hasInterrupt: Bool
  var responseMicroseconds: UInt32?
  var deliveries = 0
  var eventDeliveries = 0
  var pauses = 0
  var missingDoorbell = false

  init(model: SimulatedSCMIPlatform, hasInterrupt: Bool) {
    self.model = model
    self.hasInterrupt = hasInterrupt
    line = Line(model)
    eventLine = Line(model, events: true)
  }
  func sharedMemory(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
    .success(model)
  }
  func doorbell(_ slot: DeviceSlotHandle) -> Result<any SCMIDoorbell, DriverError> {
    missingDoorbell ? .failure(.invalidRequest("the node names no doorbell")) : .success(model)
  }
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
    .success(
      hasInterrupt ? InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: line) : nil)
  }
  func eventSharedMemory(_ slot: DeviceSlotHandle)
    -> Result<(any MmioRegisterBackend)?, DriverError>
  {
    .success(model.hasEventChannel ? model.eventMemory : nil)
  }
  func fastChannelMemory(
    _ slot: DeviceSlotHandle, address: UInt64, byteCount: UInt64
  ) -> Result<(any MmioRegisterBackend)?, DriverError> {
    .success(model.fastChannelMemory(address: address, byteCount: byteCount))
  }
  func eventInterrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
    .success(
      model.hasEventChannel
        ? InterruptSource(interrupt: InterruptHandle(rawValue: 6)!, backend: eventLine) : nil)
  }
  func responseMicroseconds(_ slot: DeviceSlotHandle) -> UInt32? { responseMicroseconds }
  var pinDescription = SCMIPinControlDescription()
  func pinControlDescription(
    _ slot: DeviceSlotHandle
  ) -> Result<SCMIPinControlDescription, DriverError> { .success(pinDescription) }
  func awaitInterrupt(microseconds: UInt32) -> Bool {
    var left = UInt64(microseconds) * 1000
    while !model.interruptAsserted {
      guard left > 0 else { return false }
      let step = min(left, 2000)
      model.advance(nanoseconds: step)
      left -= step
    }
    deliveries += 1
    return true
  }
  func awaitEventInterrupt(microseconds: UInt32) -> Bool {
    var left = UInt64(microseconds) * 1000
    while !model.eventInterruptAsserted {
      guard left > 0 else { return false }
      let step = min(left, 2000)
      model.advance(nanoseconds: step)
      left -= step
    }
    eventDeliveries += 1
    return true
  }
  func pause(microseconds: UInt32) {
    pauses += 1
    model.advance(nanoseconds: UInt64(microseconds) * 1000)
  }
  func monotonicNanoseconds() -> UInt64 { model.nanoseconds }
}

final class Journal: PowerControl, DriverLog, @unchecked Sendable {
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

/// The manager's side, recorded.
final class Manager: DriverContextBackend, @unchecked Sendable {
  let info: NodeInfo
  let journal = Journal()
  var hasSlot = true
  /// A family whose registration the manager refuses.
  var refusedFamily: String?
  var properties = [String: PropertyValue]()
  var registered: [String: any Sendable] = [:]

  init(properties: [String: PropertyValue]) {
    info = NodeInfo(
      id: 6, stableID: StableNodeID(high: 1, low: 2), name: "scmi", provider: 1,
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
    guard family != refusedFamily, node.rawValue == info.id, registered[family] == nil else {
      return .failure(.invalidRequest("not registered"))
    }
    registered[family] = implementation
    return .success(FamilyEndpoint(rawValue: node.rawValue)!)
  }
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
    .failure(.unsupported("the driver uses no family"))
  }
  func declareDependency(on: NodeHandle, kind: DependencyKind) {}
  func power() -> any PowerControl { journal }
  func log() -> any DriverLog { journal }
}

/// A platform with a few of everything.
func board() -> SimulatedSCMIConfiguration {
  var configuration = SimulatedSCMIConfiguration()
  configuration.clocks = [
    SimulatedSCMIClock(
      name: "uart", rates: .discrete([1_843_200, 3_686_400, 7_372_800]), hertz: 1_843_200),
    SimulatedSCMIClock(
      name: "pll-of-the-display-pipeline",
      rates: .range(lowest: 25_000_000, highest: 6_000_000_000, step: 125_000),
      hertz: 148_500_000),
    SimulatedSCMIClock(name: "fixed", rates: .discrete([32_768]), hertz: 32_768),
  ]
  configuration.regulators = [
    SimulatedSCMIRegulator(
      name: "vdd-core", levels: .range(lowest: 600_000, highest: 1_200_000, step: 12_500),
      microvolts: 800_000),
    SimulatedSCMIRegulator(
      name: "panel-negative-bias-supply", levels: .discrete([-6_000_000, -5_400_000, -4_000_000]),
      microvolts: -5_400_000),
  ]
  configuration.resets = [
    SimulatedSCMIReset(name: "usb-phy", latencyMicroseconds: 150),
    SimulatedSCMIReset(name: "the-reset-of-the-ethernet-mac"),
  ]
  configuration.domains = [
    SimulatedSCMIPowerDomain(name: "gpu"),
    SimulatedSCMIPowerDomain(name: "the-video-decoder-and-encoder", state: 0),
  ]
  var rx = SimulatedSCMIPin(name: "uart-rx")
  rx.function = 0xffff_ffff
  rx.configurations = [4: 1, 10: 3]
  let tx = SimulatedSCMIPin(name: "uart-tx")
  configuration.pins = [
    rx, tx,
    SimulatedSCMIPin(name: "the-pin-the-spare-signal-uses"),
  ]
  configuration.pinGroups = [
    SimulatedSCMIPinGroup(name: "uart-pins", pins: [0, 1]),
    SimulatedSCMIPinGroup(name: "spare-pin-group", pins: [2]),
  ]
  configuration.pinFunctions = [
    SimulatedSCMIPinFunction(name: "uart", groups: [0]),
    SimulatedSCMIPinFunction(name: "spare-signal-function", groups: [1]),
  ]
  var cluster = SimulatedSCMIPerformanceDomain(
    name: "cpu-cluster",
    levels: [
      SimulatedSCMIPerformanceLevel(level: 100, powerCost: 10, transitionLatencyMicroseconds: 20),
      SimulatedSCMIPerformanceLevel(level: 200, powerCost: 25, transitionLatencyMicroseconds: 30),
      SimulatedSCMIPerformanceLevel(level: 400, powerCost: 60, transitionLatencyMicroseconds: 45),
    ], currentLevel: 100)
  cluster.sustainedPerformanceLevel = 200
  cluster.sustainedFrequencyKilohertz = 1_200_000
  cluster.rateLimitMicroseconds = 500
  configuration.performanceDomains = [
    cluster,
    SimulatedSCMIPerformanceDomain(
      name: "the-graphics-processor-cluster",
      levels: [
        SimulatedSCMIPerformanceLevel(level: 50, powerCost: 5, transitionLatencyMicroseconds: 80),
        SimulatedSCMIPerformanceLevel(level: 300, powerCost: 90, transitionLatencyMicroseconds: 80),
      ], currentLevel: 50),
  ]
  return configuration
}

struct Bench {
  let model: SimulatedSCMIPlatform
  let environment: Environment
  let manager: Manager
  let driver: SCMIDriver

  init(
    _ configuration: SimulatedSCMIConfiguration = board(),
    properties: [String: PropertyValue] = ["dt.compatible": .string("arm,scmi")],
    eventKey: UInt64? = 72
  ) {
    model = SimulatedSCMIPlatform(configuration)
    environment = Environment(model: model, hasInterrupt: configuration.hasInterrupt)
    manager = Manager(properties: properties)
    driver = SCMIDriver(environment: environment, port: 70, key: 71, eventKey: eventKey)
  }

  static func started(
    _ configuration: SimulatedSCMIConfiguration = board()
  ) async throws -> Bench {
    let bench = Bench(configuration)
    try await bench.start().get()
    return bench
  }

  func start() async -> Result<Void, DriverError> {
    await driver.start(context: DriverContext(backend: manager), restart: nil)
  }
  var clocks: any ClockController {
    get throws {
      try XCTUnwrap(manager.registered[ClockFamily.familyName] as? any ClockController)
    }
  }
  var regulators: any RegulatorController {
    get throws {
      try XCTUnwrap(manager.registered[RegulatorFamily.familyName] as? any RegulatorController)
    }
  }
  var resets: any ResetController {
    get throws {
      try XCTUnwrap(manager.registered[ResetFamily.familyName] as? any ResetController)
    }
  }
  var domains: any PowerDomainController {
    get throws {
      try XCTUnwrap(manager.registered[PowerDomainFamily.familyName] as? any PowerDomainController)
    }
  }
  var pins: any PinController {
    get throws {
      try XCTUnwrap(manager.registered[PinControlFamily.familyName] as? any PinController)
    }
  }
  var performance: any PerformanceController {
    get throws {
      try XCTUnwrap(manager.registered[PerformanceFamily.familyName] as? any PerformanceController)
    }
  }
  var sensors: any PlatformSensorController {
    get throws {
      try XCTUnwrap(manager.registered[PlatformSensorFamily.familyName] as? any PlatformSensorController)
    }
  }
  /// How many commands `body` costs the platform.
  func commands<Value>(_ body: () throws -> Value) rethrows -> (Value, Int) {
    let before = model.commandCount
    let value = try body()
    return (value, model.commandCount - before)
  }
}

func isInvalid<Value>(_ result: Result<Value, DriverError>) -> Bool {
  if case .failure(.invalidRequest) = result { return true }
  return false
}
func isUnsupported<Value>(_ result: Result<Value, DriverError>) -> Bool {
  if case .failure(.unsupported) = result { return true }
  return false
}
func isHardware<Value>(_ result: Result<Value, DriverError>) -> Bool {
  if case .failure(.hardware) = result { return true }
  return false
}
func isError<Value>(_ result: Result<Value, DriverError>, _ wanted: DriverError) -> Bool {
  if case .failure(let error) = result { return error == wanted }
  return false
}

struct Lehmer: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 11 | state << 53
  }
}
