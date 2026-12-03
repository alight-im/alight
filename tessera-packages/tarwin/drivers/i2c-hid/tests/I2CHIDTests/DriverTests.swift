import HIDInput
import HIDSensors
import I2CBus
import I2CHID
import I2CHIDSimulation
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// The driver as DeviceKit runs it: started through a `DriverContext`
/// against the model, with the manager's, the kernel's and the input
/// service's sides recorded.
final class DriverTests: XCTestCase {
  /// The kernel's side of the device's interrupt: masked from delivery to
  /// completion.
  final class Line: InterruptSourceBackend, @unchecked Sendable {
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

  /// The driver process around the driver.
  final class Environment: I2CHIDEnvironment, @unchecked Sendable {
    let model: SimulatedI2CHIDDevice
    let line = Line()
    var listeners: [Listener] = []
    var signals = 0
    var register: Result<UInt16, DriverError> = .success(1)
    var refuseStreams = false
    /// Interrupts the driver waited for while bringing the device up.
    var awaited = 0

    init(model: SimulatedI2CHIDDevice) { self.model = model }
    func descriptorRegister(_ slot: DeviceSlotHandle) -> Result<UInt16, DriverError> { register }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<I2CHIDInterruptWiring, DriverError> {
      .success(.slot(InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: line)))
    }
    func awaitInterrupt(milliseconds: UInt32) -> Bool {
      guard Wire(model: model).awaitInterrupt(milliseconds: milliseconds) else { return false }
      awaited += 1
      return true
    }
    func timestampNanoseconds() -> UInt64 { model.milliseconds * 1_000_000 }
    func inputStream() throws(DriverError) -> InputReportWriter {
      if refuseStreams { throw .outOfMemory }
      let listener = Listener()
      listeners.append(listener)
      return listener.memory.writer()
    }
    func signalInput() { signals += 1 }
    var sensorRings: [RingMemory] = []
    var sensorSignals = 0
    func sensorStream() throws(DriverError) -> SensorSampleWriter {
      if refuseStreams { throw .outOfMemory }
      let memory = RingMemory()
      sensorRings.append(memory)
      return memory.sensorWriter()
    }
    func signalSensors() { sensorSignals += 1 }
    func events() -> [InputEvent] { listeners.last?.events() ?? [] }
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

  /// The manager's side of the bootstrap channel: the device's node (9)
  /// under its I2C controller's (4), which offers the `I2C` family.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let bus: (any I2CDeviceEndpoint)?
    var hasSlot = true
    var refuseRegistration = false
    var properties = [String: PropertyValue]()
    var registered: (family: String, node: NodeHandle, endpoint: any InputDeviceEndpoint)?
    var hub: (family: String, node: NodeHandle, endpoint: any SensorHubEndpoint)?
    var connections: [(family: String, node: NodeHandle)] = []

    init(properties: [String: PropertyValue], bus: (any I2CDeviceEndpoint)?) {
      info = NodeInfo(
        id: 9, stableID: StableNodeID(high: 1, low: 2), name: "touchpad", provider: 4,
        families: [], properties: properties, state: .starting, powerState: .on, driver: nil)
      self.bus = bus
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
      guard node.rawValue == info.id, !refuseRegistration else {
        return .failure(.invalidRequest("not the device's node"))
      }
      if let endpoint = implementation as? any InputDeviceEndpoint {
        registered = (family, node, endpoint)
      } else if let endpoint = implementation as? any SensorHubEndpoint {
        hub = (family, node, endpoint)
      } else {
        return .failure(.invalidRequest("not an endpoint of a family the driver offers"))
      }
      return .success(FamilyEndpoint(rawValue: node.rawValue)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      connections.append((family, node))
      guard family == "I2C", node.rawValue == info.provider, let bus else {
        return .failure(.unsupported("provider offers no \(family)"))
      }
      return .success(bus)
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { Silent() }
    func log() -> any DriverLog { Silent() }
  }

  private struct Bench {
    let model: SimulatedI2CHIDDevice
    let environment: Environment
    let manager: Manager
    let driver: I2CHIDDriver

    init(
      _ configuration: SimulatedI2CHIDConfiguration = Fixtures.touchpadDevice(),
      properties: [String: PropertyValue] = [
        "acpi.hid": .string("SYNA7DB5"), "acpi.cid": .string("PNP0C50"),
      ], bus: Bool = true
    ) {
      model = SimulatedI2CHIDDevice(configuration)
      environment = Environment(model: model)
      manager = Manager(properties: properties, bus: bus ? model : nil)
      driver = I2CHIDDriver(environment: environment, port: 70, key: 71)
    }
    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    /// What the kernel does while the device holds its line up: one
    /// notification per unmasked assertion.
    @discardableResult func pump() -> Int {
      var deliveries = 0
      while model.interruptAsserted, deliveries < 4096 {
        let before = environment.line.completions
        driver.interruptDelivered()
        deliveries += 1
        // Not completed: the line stays masked and nothing more arrives.
        if environment.line.completions == before { break }
      }
      return deliveries
    }
  }

  /// Whether the manager would offer the node to the driver: a property
  /// that lists several identities is matched one identity at a time.
  private func offered(_ properties: [String: PropertyValue]) -> Bool {
    var views = [properties]
    for (key, value) in properties {
      guard case .array(let values) = value else { continue }
      views = views.flatMap { view in
        values.map { one in
          var copy = view
          copy[key] = one
          return copy
        }
      }
    }
    return views.contains { view in
      I2CHIDDriver.manifestEntry.matchDictionaries.contains { $0.matches(view) }
    }
  }

  func testDriverClaimsTheClassByEitherFirmwareAndNothingElse() async {
    let driver = I2CHIDDriver(
      environment: Environment(model: .init(Fixtures.keyboardDevice())), port: 1, key: 2)
    func probe(_ properties: [String: PropertyValue]) async -> Bool {
      let node = NodeInfo(
        id: 9, stableID: StableNodeID(high: 1, low: 2), name: "n", provider: 4, families: [],
        properties: properties, state: .starting, powerState: .on, driver: nil)
      if case .accept = await driver.probe(node: node) { return true }
      return false
    }
    let accepted: [[String: PropertyValue]] = [
      ["acpi.hid": .string("ELAN0001"), "acpi.cid": .string("PNP0C50")],
      ["acpi.hid": .string("PNP0C50")],
      ["acpi.cid": .array([.string("ABCD0001"), .string("ACPI0C50")])],
      ["dt.compatible": .array([.string("elan,ekth3500"), .string("hid-over-i2c")])],
    ]
    for properties in accepted {
      let took = await probe(properties)
      XCTAssertTrue(took, "\(properties)")
      // What the manager matches on agrees with what the driver accepts.
      let matched = offered(properties)
      XCTAssertTrue(matched, "\(properties)")
    }
    let declined: [[String: PropertyValue]] = [
      ["acpi.hid": .string("PNP0303")], ["dt.compatible": .string("hid-over-spi")], [:],
    ]
    for properties in declined {
      let took = await probe(properties)
      XCTAssertFalse(took, "\(properties)")
      let matched = offered(properties)
      XCTAssertFalse(matched, "\(properties)")
    }
  }

  func testStartPresentsTheDeviceAndItsReportsReachTheInputService() async throws {
    let bench = Bench()
    try await bench.start().get()
    XCTAssertEqual(bench.model.findings, [])
    // The bus came from the node's provider, as the I2C family.
    XCTAssertEqual(bench.manager.connections.map(\.family), ["I2C"])
    XCTAssertEqual(bench.manager.connections.map(\.node.rawValue), [4])
    XCTAssertEqual(bench.environment.line.bound?.port, 70)
    XCTAssertEqual(bench.environment.line.bound?.key, 71)
    // Each delivery the driver waited for during bring-up was completed.
    XCTAssertEqual(bench.environment.line.completions, bench.environment.awaited)
    XCTAssertFalse(bench.model.interruptAsserted)

    let registered = try XCTUnwrap(bench.manager.registered)
    XCTAssertEqual(registered.family, "Input")
    XCTAssertEqual(registered.node.rawValue, 9)
    XCTAssertEqual(registered.endpoint.reportDescriptor, Fixtures.touchpad)
    XCTAssertEqual(bench.manager.properties["hid.vendor"], .u64(0x06cb))
    XCTAssertEqual(bench.manager.properties["hid.product"], .u64(0x7a13))
    // A touchpad, not the mouse it can also imitate.
    XCTAssertEqual(bench.manager.properties["hid.usagePage"], .u64(0x0d))
    XCTAssertEqual(bench.manager.properties["hid.usage"], .u64(5))

    let completed = bench.environment.line.completions
    let reports = (0..<5).map { Fixtures.touch(x: 100 + $0, y: 50, scan: 10 * $0) }
    for report in reports {
      bench.model.advance(milliseconds: 8)
      bench.model.input(report)
      XCTAssertEqual(bench.pump(), 1)
    }
    XCTAssertEqual(bench.environment.line.completions, completed + 5)
    let events = bench.environment.events()
    XCTAssertEqual(events.map(\.report), reports)
    XCTAssertEqual(events.map(\.timestampNanoseconds), events.map(\.timestampNanoseconds).sorted())
    XCTAssertEqual(Set(events.map(\.timestampNanoseconds)).count, 5)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testFamilyEndpointReadsAndWritesTheDevicesReports() async throws {
    let bench = Bench(Fixtures.vendorDevice())
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.manager.registered).endpoint
    XCTAssertEqual(try endpoint.read(.feature, reportID: 0x21).get(), [0x21, 1, 2, 3])
    try endpoint.send([0x21, 4, 4, 4], kind: .feature).get()
    XCTAssertEqual(bench.model.stored(type: 3, reportID: 0x21), [0x21, 4, 4, 4])
    try endpoint.send([0x22, 1, 2], kind: .output).get()
    XCTAssertEqual(bench.model.written.last?.bytes, [0x22, 1, 2])
    XCTAssertThrowsError(try endpoint.send([0x22, 1], kind: .output).get())
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStartFailsClosed() async {
    // Not this driver's node.
    let foreign = Bench(properties: ["acpi.hid": .string("PNP0303")])
    var result = await foreign.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertEqual(foreign.model.transactions, 0)

    // No slot granted.
    let slotless = Bench()
    slotless.manager.hasSlot = false
    result = await slotless.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertEqual(slotless.model.transactions, 0)

    // The provider is no I2C controller.
    let busless = Bench(bus: false)
    result = await busless.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(busless.manager.registered)

    // Firmware does not say where the HID descriptor is.
    let unnamed = Bench()
    unnamed.environment.register = .failure(.unsupported("no _DSM"))
    result = await unnamed.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertEqual(unnamed.model.transactions, 0)

    // Firmware names a register that holds no HID descriptor.
    let wrong = Bench()
    wrong.environment.register = .success(0x40)
    result = await wrong.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(wrong.manager.registered)

    // No ring to the input service.
    let ringless = Bench()
    ringless.environment.refuseStreams = true
    result = await ringless.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(ringless.manager.registered)

    // The device never comes out of reset.
    var stuck = Fixtures.touchpadDevice()
    stuck.resetMilliseconds = 1 << 40
    let dead = Bench(stuck)
    result = await dead.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(dead.manager.registered)
    XCTAssertTrue(dead.manager.properties.isEmpty)
  }

  func testSecondStartIsRefused() async throws {
    let bench = Bench()
    try await bench.start().get()
    let again = await bench.start()
    XCTAssertThrowsError(try again.get())
  }

  func testSuspendPutsTheDeviceToSleepAndATouchMeanwhileIsServedOnResume() async throws {
    let bench = Bench()
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.manager.registered).endpoint
    try await bench.driver.suspend(target: .standby).get()
    XCTAssertTrue(bench.model.asleep)
    // Nothing is asked of a sleeping device.
    let before = bench.model.transactions
    XCTAssertThrowsError(try endpoint.read(.feature, reportID: 5).get())
    XCTAssertEqual(bench.model.transactions, before)

    // The touch that wakes the system: delivered, left masked, not read.
    let touch = Fixtures.touch(x: 9, y: 9, scan: 1)
    bench.model.input(touch)
    let completed = bench.environment.line.completions
    XCTAssertEqual(bench.pump(), 1)
    XCTAssertEqual(bench.environment.line.completions, completed)
    XCTAssertEqual(bench.model.transactions, before)
    XCTAssertEqual(bench.environment.events().count, 0)

    try await bench.driver.resume().get()
    XCTAssertFalse(bench.model.asleep)
    XCTAssertEqual(bench.environment.events().map(\.report), [touch])
    XCTAssertEqual(bench.environment.line.completions, completed + 1)
    // And the device goes on as before.
    let next = Fixtures.touch(x: 10, y: 9, scan: 2)
    bench.model.input(next)
    bench.pump()
    XCTAssertEqual(bench.environment.events().map(\.report), [next])
    XCTAssertEqual(bench.model.findings, [])

    let twice = await bench.driver.resume()
    XCTAssertThrowsError(try twice.get())
    let on = await bench.driver.suspend(target: .on)
    XCTAssertThrowsError(try on.get())
  }

  func testDeviceThatLostPowerWhileSuspendedIsSetUpAgain() async throws {
    let bench = Bench()
    try await bench.start().get()
    try await bench.driver.suspend(target: .off).get()
    bench.model.resetItself()
    bench.pump()
    try await bench.driver.resume().get()
    bench.pump()
    XCTAssertEqual(bench.model.stored(type: 3, reportID: 3), [3, 3])
    let touch = Fixtures.touch(x: 1, y: 2, scan: 3)
    bench.model.input(touch)
    bench.pump()
    XCTAssertEqual(bench.environment.events().map(\.report), [touch])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStopQuietsTheDeviceAndEndsItsEndpoint() async throws {
    let bench = Bench()
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.manager.registered).endpoint
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertTrue(bench.model.asleep)
    let before = bench.model.transactions
    XCTAssertEqual(endpoint.read(.feature, reportID: 5), .failure(.deviceRemoved))
    bench.model.input(Fixtures.touch(x: 1, y: 1, scan: 1))
    bench.driver.interruptDelivered()
    XCTAssertEqual(bench.model.transactions, before)
    XCTAssertEqual(bench.environment.events().count, 0)
    // Stopping twice is harmless.
    try await bench.driver.stop(reason: .shutdown).get()
  }

  func testPrepareForRemovalStopsInputBeforeTheDeviceGoes() async throws {
    let bench = Bench()
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.manager.registered).endpoint
    try await bench.driver.prepareForRemoval().get()
    XCTAssertTrue(bench.model.asleep)
    XCTAssertEqual(endpoint.send([3, 3], kind: .feature).map { 0 }, .failure(.deviceRemoved))
    bench.model.remove()
    try await bench.driver.stop(reason: .removed).get()
  }

  func testSurpriseRemovalLeavesTheInterruptMaskedAndStopSucceeds() async throws {
    let bench = Bench()
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.manager.registered).endpoint
    bench.model.input(Fixtures.touch(x: 1, y: 1, scan: 1))
    bench.model.remove()
    let completed = bench.environment.line.completions
    bench.driver.interruptDelivered()
    XCTAssertEqual(bench.environment.line.completions, completed)
    XCTAssertEqual(endpoint.read(.feature, reportID: 5), .failure(.deviceRemoved))
    try await bench.driver.stop(reason: .removed).get()
  }

  func testDeviceGivenUpStopsInterrupting() async throws {
    let bench = Bench(Fixtures.keyboardDevice())
    try await bench.start().get()
    bench.model.tamper { write, answer in write.isEmpty ? [0xff, 0xff] : answer }
    var deliveries = 0
    var masked = false
    while !masked, deliveries < 10_000 {
      bench.model.advance(milliseconds: 1)
      bench.model.input([0, 0, 4, 0, 0, 0, 0, 0])
      let before = bench.environment.line.completions
      let made = bench.pump()
      deliveries += made
      masked = made > 0 && bench.environment.line.completions - before < made
    }
    XCTAssertTrue(masked, "the driver kept completing the interrupt of a device it cannot read")
    // Bounded: a handful of bad reads, one reset, a handful more.
    XCTAssertLessThan(deliveries, 64)
    XCTAssertEqual(bench.environment.events().count, 0)
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("malformed"))
  }
}
