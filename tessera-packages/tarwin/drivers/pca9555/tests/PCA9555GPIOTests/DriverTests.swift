import XCTest

@testable import PCA9555GPIO
import GPIOBus
import I2CBus
import PCA9555Simulation
import Synchronization
import TarwinDeviceKit

/// The expander driver as DeviceKit runs it: started on a node of the
/// I2C bus, wired to a GPIO controller's line for its INT, with the
/// manager's and the kernel's sides recorded.
final class DriverTests: XCTestCase {
  /// The GPIO controller end of the INT line: a single line whose
  /// interrupt backend records binding and completion.
  final class ParentLine: GPIOLineEndpoint, InterruptSourceBackend, @unchecked Sendable {
    var direction: GPIODirection?
    var released = 0
    var claims = 0
    var bound: (port: UInt64, key: UInt64)?
    var completions = 0

    func configure(_ direction: GPIODirection) -> Result<Void, DriverError> {
      self.direction = direction
      return .success(())
    }
    func read() -> Result<Bool, DriverError> { .success(false) }
    func write(high: Bool) -> Result<Void, DriverError> { .success(()) }
    func interrupt(trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError> {
      guard trigger == .levelLow else { return .failure(.unsupported("levels only")) }
      claims += 1
      return .success(self)
    }
    func releaseInterrupt() -> Result<Void, DriverError> {
      released += 1
      return .success(())
    }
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

  final class Environment: PCA9555Environment, @unchecked Sendable {
    var wiring: (controller: NodeHandle, line: Int)? = (NodeHandle(rawValue: 9)!, 3)
    var notified: [(port: UInt64, key: UInt64)] = []

    func interrupt(_ slot: DeviceSlotHandle) -> Result<(controller: NodeHandle, line: Int)?, DriverError> {
      .success(wiring)
    }
    func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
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
    let chip: SimulatedPCA9555
    let parentLine: ParentLine
    var properties = [String: PropertyValue]()
    var registered: (family: String, node: NodeHandle, bus: any GPIOController)?
    var refuseRegistration = false

    init(chip: SimulatedPCA9555, parentLine: ParentLine, properties: [String: PropertyValue]) {
      self.chip = chip
      self.parentLine = parentLine
      info = NodeInfo(
        id: 6, stableID: StableNodeID(high: 1, low: 2), name: "gpioexpander0", provider: 1,
        families: [], properties: properties, state: .starting, powerState: .on, driver: nil)
    }
    func node() -> NodeInfo { info }
    func slot() -> DeviceSlotHandle? { DeviceSlotHandle(rawValue: 3) }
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
      switch family {
      case I2CFamily.familyName: return .success(chip)
      case GPIOFamily.familyName: return .success(parentLine)
      default: return .failure(.unsupported("no such family"))
      }
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { journal }
    func log() -> any DriverLog { journal }
  }

  private struct Bench {
    let chip: SimulatedPCA9555
    let parentLine = ParentLine()
    let environment = Environment()
    let manager: Manager
    let driver: PCA9555Driver

    init(
      properties: [String: PropertyValue] = ["dt.compatible": .string("nxp,pca9555")],
      chip: SimulatedPCA9555 = SimulatedPCA9555()
    ) {
      self.chip = chip
      driver = PCA9555Driver(environment: environment, port: 5, key: 6)
      manager = Manager(chip: chip, parentLine: parentLine, properties: properties)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
  }

  func testProbe() async {
    let bench = Bench()
    guard case .accept = await bench.driver.probe(node: bench.manager.node()) else {
      return XCTFail("refused its own compatible")
    }
    let other = Bench(properties: ["dt.compatible": .string("nxp,pcal9554b")])
    guard case .decline = await other.driver.probe(node: other.manager.node()) else {
      return XCTFail("accepted a stranger")
    }
  }

  func testStartRegistersTheFamily() async {
    let bench = Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    XCTAssertEqual(bench.manager.registered?.family, GPIOFamily.familyName)
    XCTAssertEqual(bench.manager.properties["gpio.lines"], .u64(16))
    // The INT line was taken as level-low input.
    XCTAssertEqual(bench.parentLine.direction, .input)
    XCTAssertEqual(bench.parentLine.claims, 1)
    XCTAssertNotNil(bench.parentLine.bound)
  }

  func testStartWithoutWiringHasNoInterrupt() async {
    let bench = Bench()
    bench.environment.wiring = nil
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    XCTAssertEqual(bench.parentLine.claims, 0)
  }

  func testInterruptDeliveredServesAndCompletes() async {
    let bench = Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard let bus = bench.manager.registered?.bus else { return XCTFail("no bus") }
    guard case .success(let backend) = bus.interrupt(line: 2, trigger: .risingEdge) else {
      return XCTFail("claim refused")
    }
    _ = backend.bind(port: 77, key: 78)
    bench.chip.driveBoard(line: 2, high: true)
    bench.driver.interruptDelivered()
    // The completion count moved even though noteDelivery's kernel-side
    // state is the driver's own: service ran and the line completed.
    XCTAssertEqual(bench.parentLine.completions, 1)
  }

  func testStopIsQuiet() async {
    let bench = Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard case .success = await bench.driver.stop(reason: .shutdown) else {
      return XCTFail("stop refused")
    }
    guard let bus = bench.manager.registered?.bus else { return XCTFail("no bus") }
    switch bus.read(line: 0) {
    case .failure(.deviceRemoved): break
    case let other: XCTFail("read after stop: \(other)")
    }
    // The line's interrupt goes back to the controller: the takeover at
    // start and this release are the two.
    XCTAssertEqual(bench.parentLine.released, 2)
  }

  func testSuspendResume() async {
    let bench = Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard case .success = await bench.driver.suspend(target: .off) else {
      return XCTFail("suspend refused")
    }
    guard case .success = await bench.driver.resume() else { return XCTFail("resume refused") }
    guard let bus = bench.manager.registered?.bus else { return XCTFail("no bus") }
    switch bus.read(line: 0) {
    case .success: break
    case .failure(let error): XCTFail("\(error)")
    }
  }

  func testRefusedRegistrationReleasesLine() async {
    let bench = Bench()
    bench.manager.refuseRegistration = true
    guard case .failure = await bench.start() else { return XCTFail("started unregistered") }
    // One release takes the line over before claiming, one gives it back
    // when registration fails.
    XCTAssertEqual(bench.parentLine.released, 2)
  }
}

// MARK: - Eight-line geometry through the driver

extension DriverTests {
  /// A PCA9554 node starts exactly as the PCA9555's does, publishing
  /// eight lines rather than sixteen.
  func testEightLineStartPublishesEightLines() async {
    let bench = Bench(
      properties: ["dt.compatible": .string("nxp,pca9554")],
      chip: SimulatedPCA9555(variant: .eight))
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    XCTAssertEqual(bench.manager.registered?.family, GPIOFamily.familyName)
    XCTAssertEqual(bench.manager.properties["gpio.lines"], .u64(8))
    guard let bus = bench.manager.registered?.bus else { return XCTFail("no bus") }
    XCTAssertEqual(bus.lineCount, 8)
    // Line seven is served; line eight is not there.
    switch bus.read(line: 7) {
    case .success: break
    case .failure(let error): XCTFail("\(error)")
    }
    switch bus.read(line: 8) {
    case .failure(.invalidRequest): break
    case let other: XCTFail("line 8: \(other)")
    }
    XCTAssertTrue(bench.chip.findings.isEmpty)
  }

  func testProbeAcceptsEveryCompatible() async {
    for name in PCA9555Driver.compatibles {
      let bench = Bench(properties: ["dt.compatible": .string(name)])
      guard case .accept = await bench.driver.probe(node: bench.manager.node()) else {
        return XCTFail("refused \(name)")
      }
    }
  }

  /// A chip with no INT pin is never wired to a GPIO line, even when
  /// firmware names interrupt wiring.
  func testInterruptlessChipsDoNotTakeAnInterruptLine() async {
    let chips: [(String, PCA9555Variant, UInt64)] = [
      ("nxp,pca9536", .fourPulledUp, 4),
      ("nxp,pca9557", .eightOpenDrain, 8),
    ]
    for (name, variant, count) in chips {
      let bench = Bench(
        properties: ["dt.compatible": .string(name)],
        chip: SimulatedPCA9555(variant: variant))
      guard case .success = await bench.start() else { return XCTFail("did not start") }
      XCTAssertEqual(bench.manager.properties["gpio.lines"], .u64(count))
      XCTAssertEqual(bench.parentLine.claims, 0)
      XCTAssertEqual(bench.parentLine.released, 0)
      XCTAssertNil(bench.parentLine.direction)
    }
  }
}
