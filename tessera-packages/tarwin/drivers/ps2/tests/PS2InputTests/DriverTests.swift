import HIDInput
import PS2Input
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// The controller driver as DeviceKit runs it: started through a
/// `DriverContext`, with the manager's and the input service's sides
/// recorded.
final class DriverTests: XCTestCase {
  /// The kernel's side of one interrupt: masked from delivery to completion.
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

  /// The input service's end of one device's ring.
  final class Stream {
    var listener = Listener()
    func events() -> [InputEvent] { listener.events() }
  }

  /// The driver process around the driver.
  final class Environment: PS2DriverEnvironment, @unchecked Sendable {
    let backend: any PS2PortBackend
    let waiter: any PS2Delay
    var lines: [PS2Port: Line] = [.first: Line(), .second: Line()]
    /// Every ring the driver asked for, oldest first.
    var streams: [PS2Port: [Stream]] = [:]
    var signals: [PS2Port: Int] = [:]
    var clock: UInt64 = 0
    var refuseStreams = false

    init(backend: any PS2PortBackend, waiter: any PS2Delay) {
      self.backend = backend
      self.waiter = waiter
    }
    func ports(_ slot: DeviceSlotHandle) -> Result<PS2PortBlock, DriverError> {
      .success(PS2PortBlock(ports: backend, dataPort: 0x60, commandPort: 0x64))
    }
    func interrupt(_ slot: DeviceSlotHandle, port: PS2Port) -> Result<InterruptSource?, DriverError>
    {
      .success(
        lines[port].map {
          InterruptSource(interrupt: InterruptHandle(rawValue: 1 + UInt64(port.rawValue))!, backend: $0)
        })
    }
    func delay() -> any PS2Delay { waiter }
    func timestampNanoseconds() -> UInt64 {
      clock += 1000
      return clock
    }
    func inputStream(port: PS2Port) throws(DriverError) -> InputReportWriter {
      if refuseStreams { throw .outOfMemory }
      let stream = Stream()
      streams[port, default: []].append(stream)
      return stream.listener.memory.writer(device: UInt16(port.rawValue))
    }
    func signalInput(port: PS2Port) { signals[port, default: 0] += 1 }
    func events(_ port: PS2Port) -> [InputEvent] { streams[port]?.last?.events() ?? [] }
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
    var next: UInt64 = 100
    /// Published children that are still there.
    var children: [NodeHandle: NodeDescriptionInput] = [:]
    var endpoints: [NodeHandle: any InputDeviceEndpoint] = [:]
    var families: [NodeHandle: String] = [:]

    init(properties: [String: PropertyValue] = ["acpi.hid": .string("PNP0303")]) {
      info = NodeInfo(
        id: 9, stableID: StableNodeID(high: 1, low: 2), name: "kbd", provider: 1, families: [],
        properties: properties, state: .starting, powerState: .on, driver: nil)
    }
    func node() -> NodeInfo { info }
    func slot() -> DeviceSlotHandle? { hasSlot ? DeviceSlotHandle(rawValue: 3) : nil }
    func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
    func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
      .failure(.firmwareMissing(name))
    }
    func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
      next += 1
      let handle = NodeHandle(rawValue: next)!
      children[handle] = child
      return .success(handle)
    }
    func unpublish(child: NodeHandle) {
      children[child] = nil
      endpoints[child] = nil
    }
    func setProperty(key: String, value: PropertyValue) { properties[key] = value }
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      guard children[node] != nil, let endpoint = implementation as? any InputDeviceEndpoint else {
        return .failure(.invalidRequest("not a published input device"))
      }
      endpoints[node] = endpoint
      families[node] = family
      return .success(FamilyEndpoint(rawValue: node.rawValue)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      .failure(.invalidRequest("the controller uses no family"))
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { Silent() }
    func log() -> any DriverLog { Silent() }

    func child(_ name: String) -> NodeHandle? { children.first { $0.value.name == name }?.key }
    func endpoint(_ name: String) throws -> any InputDeviceEndpoint {
      try XCTUnwrap(child(name).flatMap { endpoints[$0] })
    }
  }

  private struct Bench {
    let machine: Machine
    let environment: Environment
    let manager = Manager()
    let driver: PS2ControllerDriver

    init() throws {
      machine = try Machine()
      environment = Environment(backend: machine, waiter: machine)
      driver = PS2ControllerDriver(environment: environment, port: 70, firstKey: 71, secondKey: 72)
    }
    func start() async throws {
      try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    }
    /// The port whose interrupt line the controller holds up, if any: the
    /// status register says a byte waits and whose it is.
    func asserted() throws -> PS2Port? {
      let status = try machine.load8(port: 0x64).get()
      return status & 1 == 0 ? nil : status & 0x20 != 0 ? .second : .first
    }
    /// What the kernel does until the controller is quiet: one notification
    /// per raised line (a masked line raises none).
    func pump() throws {
      var quiet = 0
      while quiet < 3 {
        if let port = try asserted() {
          let before = environment.lines[port]!.completions
          driver.interruptDelivered(port: port)
          // A line that was not completed stays masked: nothing more arrives.
          if environment.lines[port]!.completions == before { return }
          quiet = 0
        } else {
          quiet += 1
        }
        machine.wait(microseconds: 2000)
      }
    }
    func keys() throws -> [Set<UInt32>] {
      let layout = try HIDReportDescriptor(bytes: try manager.endpoint("keyboard").reportDescriptor)
      return try environment.events(.first).map { try keysDown($0.report, layout) }
    }
  }

  func testStartPresentsBothDevicesAndTheirReportsReachTheInputService() async throws {
    let bench = try Bench()
    defer { bench.machine.stop() }
    try await bench.start()
    XCTAssertEqual(bench.environment.lines[.first]?.bound?.key, 71)
    XCTAssertEqual(bench.environment.lines[.second]?.bound?.key, 72)
    XCTAssertEqual(bench.environment.lines[.second]?.bound?.port, 70)
    XCTAssertEqual(bench.manager.properties["power.wakeCapable"], .bool(true))

    // Two children, each an Input device that says what it is.
    let keyboard = try XCTUnwrap(bench.manager.child("keyboard"))
    let mouse = try XCTUnwrap(bench.manager.child("mouse"))
    XCTAssertEqual(bench.manager.families[keyboard], "Input")
    XCTAssertEqual(bench.manager.families[mouse], "Input")
    XCTAssertEqual(bench.manager.children[keyboard]?.properties["hid.usage"], .u64(6))
    XCTAssertEqual(bench.manager.children[mouse]?.properties["hid.usage"], .u64(2))
    XCTAssertNotEqual(
      bench.manager.children[keyboard]?.busLocalAddress,
      bench.manager.children[mouse]?.busLocalAddress)

    XCTAssertEqual(bench.environment.signals[.first] ?? 0, 0)
    // The input service finds the ring empty and sleeps on it.
    XCTAssertTrue(bench.environment.events(.first).isEmpty)
    try bench.machine.key("a", down: true)
    try bench.pump()
    try bench.machine.key("a", down: false)
    try bench.pump()
    XCTAssertEqual(try bench.keys(), [[0x04], []])
    XCTAssertGreaterThan(bench.environment.lines[.first]!.completions, 0)
    XCTAssertGreaterThan(bench.environment.signals[.first] ?? 0, 0)
    XCTAssertTrue(bench.environment.events(.second).isEmpty)

    try bench.machine.pointer(dx: 7, dy: 3)
    try bench.pump()
    XCTAssertFalse(bench.environment.events(.second).isEmpty)
    XCTAssertGreaterThan(bench.environment.lines[.second]!.completions, 0)
    XCTAssertTrue(bench.environment.events(.first).isEmpty)

    // Lights go through the keyboard's endpoint; a report the descriptor
    // does not declare goes nowhere.
    let endpoint = try bench.manager.endpoint("keyboard")
    let layout = try HIDReportDescriptor(bytes: endpoint.reportDescriptor)
    var lights = try XCTUnwrap(HIDReportBuilder(.output, reportID: 0, descriptor: layout))
    try lights.set(HIDUsage(page: 8, id: 2), to: 1, descriptor: layout)
    try endpoint.send(lights.bytes, kind: .output).get()
    XCTAssertEqual(try endpoint.read(.output, reportID: 0).get(), lights.bytes)
    guard case .failure = endpoint.send(lights.bytes + [0, 0], kind: .output) else {
      return XCTFail("an undeclared report was sent")
    }
    guard case .failure = try bench.manager.endpoint("mouse").send([1], kind: .output) else {
      return XCTFail("a mouse took an output report")
    }
  }

  func testOnlyAnArmedPortWakesAndTheWakingKeyIsDelivered() async throws {
    let bench = try Bench()
    defer { bench.machine.stop() }
    try await bench.start()
    bench.driver.armWake([.first])
    try await bench.driver.suspend(target: .off).get()
    guard case .failure(.invalidRequest) = try bench.manager.endpoint("keyboard").read(
      .output, reportID: 0)
    else { return XCTFail("a suspended driver answered") }

    // The mouse is switched off: moving it raises nothing.
    try bench.machine.pointer(dx: 5, dy: 5)
    bench.machine.wait(microseconds: 50_000)
    XCTAssertNil(try bench.asserted())

    // A key raises the keyboard's line. The driver takes the notification
    // but leaves the line masked until it is resumed.
    try bench.machine.key("w", down: true)
    bench.machine.wait(microseconds: 50_000)
    XCTAssertEqual(try bench.asserted(), .first)
    let before = bench.environment.lines[.first]!.completions
    bench.driver.interruptDelivered(port: .first)
    XCTAssertEqual(bench.environment.lines[.first]!.completions, before)
    XCTAssertTrue(bench.environment.events(.first).isEmpty)

    try await bench.driver.resume().get()
    XCTAssertEqual(bench.environment.lines[.first]!.completions, before + 1)
    try bench.pump()
    XCTAssertEqual(try bench.keys().last, [0x1a])
    // Both devices work as before.
    try bench.machine.key("w", down: false)
    try bench.machine.pointer(dx: 2, dy: 2)
    try bench.pump()
    XCTAssertEqual(try bench.keys().last, [])
    XCTAssertFalse(bench.environment.events(.second).isEmpty)
    // Suspend and resume are refused out of order.
    guard case .failure = await bench.driver.resume() else { return XCTFail("resumed twice") }
    guard case .failure = await bench.driver.suspend(target: .on) else {
      return XCTFail("suspended to on")
    }
  }

  func testStoppingSilencesTheControllerAndWithdrawsItsDevices() async throws {
    let bench = try Bench()
    defer { bench.machine.stop() }
    try await bench.start()
    let endpoint = try bench.manager.endpoint("keyboard")
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertTrue(bench.manager.children.isEmpty)
    guard case .failure(.invalidRequest) = endpoint.read(.output, reportID: 0) else {
      return XCTFail("a stopped driver answered")
    }
    // No interrupt is left for nobody to handle.
    try bench.machine.key("a", down: true)
    try bench.machine.pointer(dx: 5, dy: 5)
    bench.machine.wait(microseconds: 50_000)
    XCTAssertNil(try bench.asserted())
    bench.driver.interruptDelivered(port: .first)
    XCTAssertEqual(bench.environment.lines[.first]!.completions, 0)

    // The same driver starts again on the same hardware.
    try await bench.start()
    try bench.machine.key("a", down: false)
    try bench.machine.key("b", down: true)
    try bench.pump()
    XCTAssertEqual(try bench.keys().last, [0x05])
  }

  func testARemovedControllerIsNeverTouchedAgain() async throws {
    let bench = try Bench()
    try await bench.start()
    let endpoint = try bench.manager.endpoint("keyboard")
    bench.machine.stop()
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertTrue(bench.manager.children.isEmpty)
    guard case .failure(.deviceRemoved) = endpoint.read(.output, reportID: 0) else {
      return XCTFail("a removed device answered")
    }
  }

  func testPreparingForRemovalClosesTheServiceBeforeTheDeviceGoes() async throws {
    let bench = try Bench()
    defer { bench.machine.stop() }
    try await bench.start()
    let endpoint = try bench.manager.endpoint("keyboard")
    try await bench.driver.prepareForRemoval().get()
    guard case .failure(.invalidRequest) = endpoint.read(.output, reportID: 0) else {
      return XCTFail("a leaving driver answered")
    }
    try bench.machine.key("a", down: true)
    bench.machine.wait(microseconds: 50_000)
    XCTAssertNil(try bench.asserted())
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertTrue(bench.manager.children.isEmpty)
  }

  // MARK: On a scripted controller

  private func scripted(_ chip: Chip) -> (Environment, Manager, PS2ControllerDriver) {
    let environment = Environment(backend: chip, waiter: chip)
    return (
      environment, Manager(),
      PS2ControllerDriver(environment: environment, port: 70, firstKey: 71, secondKey: 72)
    )
  }

  func testAKeyboardThatGoesAndComesBackIsANewDevice() async throws {
    let chip = Chip()
    let (environment, manager, driver) = scripted(chip)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let first = try XCTUnwrap(manager.child("keyboard"))
    let old = try manager.endpoint("keyboard")
    XCTAssertNil(manager.child("mouse"))

    // It announces itself and then answers nothing: it is gone.
    chip.keyboardAnswers = false
    chip.queue.append(0xaa)
    driver.interruptDelivered(port: .first)
    XCTAssertTrue(manager.children.isEmpty)
    guard case .failure(.deviceRemoved) = old.read(.output, reportID: 0) else {
      return XCTFail("the endpoint of an unplugged keyboard answered")
    }

    // A keyboard is plugged in: a new node, a new ring, a new endpoint,
    // and the old endpoint stays dead.
    chip.keyboardAnswers = true
    chip.queue.append(0xaa)
    driver.interruptDelivered(port: .first)
    let second = try XCTUnwrap(manager.child("keyboard"))
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(environment.streams[.first]?.count, 2)
    chip.queue += [0x1c]
    driver.interruptDelivered(port: .first)
    XCTAssertEqual(environment.events(.first).count, 1)
    XCTAssertTrue(environment.streams[.first]![0].events().isEmpty)
    guard case .failure(.deviceRemoved) = old.read(.output, reportID: 0) else {
      return XCTFail("the old endpoint reached the new keyboard")
    }
    XCTAssertNoThrow(try manager.endpoint("keyboard").read(.output, reportID: 0).get())
    XCTAssertEqual(environment.lines[.first]?.completions, 3)
  }

  func testStartFailsClosed() async throws {
    // No controller behind the ports.
    let absent = Chip()
    absent.present = false
    var (environment, manager, driver) = scripted(absent)
    guard case .failure = await driver.start(context: DriverContext(backend: manager), restart: nil)
    else { return XCTFail("started without a controller") }
    XCTAssertTrue(manager.children.isEmpty)
    XCTAssertNil(environment.lines[.first]?.bound)

    // No slot, no keyboard interrupt, a node that is something else.
    (environment, manager, driver) = scripted(Chip())
    manager.hasSlot = false
    guard case .failure = await driver.start(context: DriverContext(backend: manager), restart: nil)
    else { return XCTFail("started without a slot") }
    manager.hasSlot = true
    environment.lines[.first] = nil
    guard case .failure = await driver.start(context: DriverContext(backend: manager), restart: nil)
    else { return XCTFail("started without its interrupt") }
    let other = Manager(properties: ["acpi.hid": .string("PNP0501")])
    guard case .decline = await driver.probe(node: other.info) else {
      return XCTFail("accepted a serial port")
    }
    guard case .failure = await driver.start(context: DriverContext(backend: other), restart: nil)
    else { return XCTFail("started on a serial port") }

    // A device that cannot be given a ring is left out; the driver runs.
    (environment, manager, driver) = scripted(Chip())
    environment.refuseStreams = true
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    XCTAssertTrue(manager.children.isEmpty)
    XCTAssertFalse(driver.diagnostics(topic: "state").isEmpty)
    // The failed starts left nothing behind that refuses a later one.
    try await driver.stop(reason: .unbind).get()
    environment.refuseStreams = false
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    XCTAssertNotNil(manager.child("keyboard"))
  }

  func testProbeAndManifestAgreeOnTheControllerNode() async throws {
    let driver = scripted(Chip()).2
    let nodes: [([String: PropertyValue], Bool)] = [
      (["acpi.hid": .string("PNP0303")], true), (["acpi.hid": .string("PNP030B")], true),
      (["acpi.hid": .string("ACME0001"), "acpi.cid": .string("PNP0303")], true),
      (["acpi.hid": .string("PNP0F13")], false), (["dt.compatible": .string("arm,pl031")], false),
      ([:], false),
    ]
    for (properties, expected) in nodes {
      let manager = Manager(properties: properties)
      let accepted: Bool
      if case .accept = await driver.probe(node: manager.info) { accepted = true } else {
        accepted = false
      }
      XCTAssertEqual(accepted, expected, "\(properties)")
      let matched = PS2ControllerDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(properties)
      }
      XCTAssertEqual(matched, expected, "\(properties)")
    }
  }

  /// Benchmark: an interrupt's cost through the driver does not grow with
  /// the number of keys typed before it.
  func testInterruptCostStaysFlat() async throws {
    let chip = Chip()
    let (environment, manager, driver) = scripted(chip)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    var costs = [Int]()
    let rounds = 8000
    let began = ContinuousClock.now
    for _ in 0..<rounds {
      let before = chip.accesses
      chip.queue += [0x1c]
      driver.interruptDelivered(port: .first)
      chip.queue += [0xf0, 0x1c]
      driver.interruptDelivered(port: .first)
      costs.append(chip.accesses - before)
      XCTAssertEqual(environment.events(.first).count, 2)
    }
    let elapsed = ContinuousClock.now - began
    XCTAssertEqual(environment.lines[.first]?.completions, rounds * 2)
    let early = costs[..<1000].reduce(0, +), late = costs[(rounds - 1000)...].reduce(0, +)
    print(
      "a key press and release through the driver: \(late / 1000) port accesses, "
        + "\(elapsed / rounds) each over \(rounds) rounds")
    XCTAssertLessThanOrEqual(late * 10, early * 11)
  }
}
