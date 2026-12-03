import DesignWareGPIO
import DesignWareGPIOSimulation
import GPIOBus
import Synchronization
import TarwinDeviceKit
import XCTest

/// The kernel's side of one of the controller's interrupts.
final class KernelLine: InterruptSourceBackend, @unchecked Sendable {
  var bound: (port: UInt64, key: UInt64)?
  var completions = 0
  func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    bound = (port, key)
    return .success(())
  }
  func complete() -> Result<Void, DriverError> {
    completions += 1
    return .success(())
  }
  func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
    .success(())
  }
}

final class Environment: DesignWareGPIOEnvironment, @unchecked Sendable {
  let model: any MmioRegisterBackend
  var lines: [KernelLine]
  var ports: Result<DesignWareGPIODescription, DriverError>
  /// Notifications queued on ports, in order.
  var notified: [(port: UInt64, key: UInt64)] = []
  /// Ports whose owner is gone.
  var deadPorts: Set<UInt64> = []

  init(model: any MmioRegisterBackend, widths: [Int], interrupts: Int) {
    self.model = model
    lines = (0..<interrupts).map { _ in KernelLine() }
    ports = .success(DesignWareGPIODescription(widths: widths)!)
  }
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
    .success(model)
  }
  func interrupts(_ slot: DeviceSlotHandle) -> Result<[InterruptSource], DriverError> {
    .success(
      lines.enumerated().map {
        InterruptSource(interrupt: InterruptHandle(rawValue: UInt64($0.offset) + 5)!, backend: $0.element)
      })
  }
  func description(_ slot: DeviceSlotHandle) -> Result<DesignWareGPIODescription, DriverError> {
    ports
  }
  func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    guard !deadPorts.contains(port) else { return .failure(.invalidRequest("no such port")) }
    notified.append((port, key))
    return .success(())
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
  var registered: (family: String, node: NodeHandle, bus: any GPIOController)?

  init(properties: [String: PropertyValue]) {
    info = Self.node(properties)
  }
  static func node(_ properties: [String: PropertyValue]) -> NodeInfo {
    NodeInfo(
      id: 6, stableID: StableNodeID(high: 1, low: 2), name: "gpio0", provider: 1,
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
      let bus = implementation as? any GPIOController
    else { return .failure(.invalidRequest("not the controller's node")) }
    registered = (family, node, bus)
    return .success(FamilyEndpoint(rawValue: node.rawValue)!)
  }
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
    .failure(.unsupported("the controller uses no family"))
  }
  func declareDependency(on: NodeHandle, kind: DependencyKind) {}
  func power() -> any PowerControl { journal }
  func log() -> any DriverLog { journal }
}

/// The driver as DeviceKit runs it, against the register model, with the
/// manager's and the kernel's sides recorded.
struct Bench {
  static let port: UInt64 = 70
  static let key: UInt64 = 700

  let model: SimulatedDesignWareGPIO
  let environment: Environment
  let manager: Manager
  let driver: DesignWareGPIODriver

  init(
    widths: [Int] = [32], layout: SimulatedDesignWareGPIO.Layout = .standard,
    detectsBothEdges: Bool = false, interrupts: Int = 1,
    properties: [String: PropertyValue]? = nil
  ) {
    model = SimulatedDesignWareGPIO(
      widths: widths, layout: layout, detectsBothEdges: detectsBothEdges)
    environment = Environment(model: model, widths: widths, interrupts: interrupts)
    manager = Manager(
      properties: properties ?? [
        "dt.compatible": .string(layout == .standard ? "snps,dw-apb-gpio" : "apm,dw-apb-gpio")
      ])
    driver = DesignWareGPIODriver(environment: environment, port: Self.port, key: Self.key)
  }
  func start() async -> Result<Void, DriverError> {
    await driver.start(context: DriverContext(backend: manager), restart: nil)
  }
  var bus: any GPIOController {
    get throws { try XCTUnwrap(manager.registered?.bus) }
  }
  func line(_ number: Int) throws -> GPIOScopedLine {
    GPIOScopedLine(controller: try bus, line: number)
  }
  /// What the kernel does while the controller holds an interrupt up: one
  /// notification per unmasked assertion. Returns how many there were.
  @discardableResult func deliver() -> Int {
    var count = 0
    while count < 256 {
      let index: Int
      if environment.lines.count > 1 {
        guard let asserted = environment.lines.indices.first(where: {
          model.interruptAsserted(pin: $0)
        }) else { break }
        index = asserted
      } else {
        guard model.interruptAsserted else { break }
        index = 0
      }
      let before = environment.lines[index].completions
      driver.interruptDelivered(key: Self.key + UInt64(index))
      count += 1
      if environment.lines[index].completions == before { break }
    }
    return count
  }
  /// A line's interrupt bound to `port` with the line number as its key.
  func watch(_ number: Int, _ trigger: GPIOTrigger, port: UInt64 = 90) throws -> InterruptSource {
    let source = InterruptSource(
      interrupt: InterruptHandle(rawValue: UInt64(number) + 100)!,
      backend: try line(number).interrupt(trigger: trigger).get())
    try source.bind(port: port, key: UInt64(number)).get()
    return source
  }
  var keys: [UInt64] { environment.notified.map(\.key) }
}

/// A deterministic generator, so a failing case can be replayed.
struct Lehmer: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 11 | state << 53
  }
}

/// Writes flattened device trees.
struct TreeWriter {
  private var structure: [UInt8] = []
  private var strings: [UInt8] = []
  private var offsets: [String: UInt32] = [:]

  private mutating func word(_ value: UInt32) {
    structure += [UInt8(value >> 24), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
  }
  private mutating func pad() { while structure.count % 4 != 0 { structure.append(0) } }

  mutating func begin(_ name: String) {
    word(1)
    structure += Array(name.utf8) + [0]
    pad()
  }
  mutating func end() { word(2) }
  mutating func property(_ name: String, _ value: [UInt8]) {
    let offset: UInt32
    if let known = offsets[name] {
      offset = known
    } else {
      offset = UInt32(strings.count)
      offsets[name] = offset
      strings += Array(name.utf8) + [0]
    }
    word(3)
    word(UInt32(value.count))
    word(offset)
    structure += value
    pad()
  }
  mutating func property(_ name: String, cells: [UInt32]) {
    property(name, cells.flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 0xff), UInt8($0 >> 8 & 0xff), UInt8($0 & 0xff)] })
  }
  mutating func property(_ name: String, strings values: [String]) {
    property(name, values.flatMap { Array($0.utf8) + [0] })
  }

  func blob() -> [UInt8] {
    var finished = self
    finished.word(9)
    let structOffset: UInt32 = 40 + 16
    let stringOffset = structOffset + UInt32(finished.structure.count)
    let total = stringOffset + UInt32(strings.count)
    var header = TreeWriter()
    for value in [
      0xd00d_feed, total, structOffset, stringOffset, 40, 17, 16, 0, UInt32(strings.count),
      UInt32(finished.structure.count),
    ] { header.word(value) }
    return header.structure + [UInt8](repeating: 0, count: 16) + finished.structure + strings
  }
}
