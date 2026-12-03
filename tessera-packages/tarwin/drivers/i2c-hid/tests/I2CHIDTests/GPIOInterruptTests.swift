import GPIOBus
import HIDInput
import HIDSensors
import I2CBus
import I2CHID
import I2CHIDSimulation
import PL061GPIO
import PL061Simulation
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// The device's interrupt as laptops and phones wire it: a line of a GPIO
/// controller. The shipped PL061 driver runs the controller's model, the
/// device's model drives one of its pins, and the HID driver takes that
/// line from the controller's `GPIO` family.
final class GPIOInterruptTests: XCTestCase {
  static let pin = 3
  static let controllerNode: UInt64 = 6

  /// The manager's side of one driver's bootstrap channel.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    var registered: (family: String, implementation: any Sendable)?
    var connections: [(family: String, node: UInt64)] = []
    var properties = [String: PropertyValue]()
    /// What `connect` answers, by family and node.
    var offers: (String, UInt64) -> (any Sendable)? = { _, _ in nil }

    init(id: UInt64, provider: UInt64, properties: [String: PropertyValue]) {
      info = NodeInfo(
        id: id, stableID: StableNodeID(high: 1, low: id), name: "n\(id)", provider: provider,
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
      guard node.rawValue == info.id else { return .failure(.invalidRequest("not its node")) }
      registered = (family, implementation)
      return .success(FamilyEndpoint(rawValue: node.rawValue)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      connections.append((family, node.rawValue))
      guard let endpoint = offers(family, node.rawValue) else {
        return .failure(.unsupported("node offers no \(family)"))
      }
      return .success(endpoint)
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { DriverTests.Silent() }
    func log() -> any DriverLog { DriverTests.Silent() }
  }

  /// The machine: both models, the wire between them, the kernel's side of
  /// the controller's interrupt and the HID driver's port.
  final class Board: @unchecked Sendable {
    let pad: SimulatedI2CHIDDevice
    let gpio = SimulatedPL061()
    let activeLow: Bool
    /// The controller's own interrupt, at the kernel.
    let controllerLine = DriverTests.Line()
    /// Notifications queued on ports, oldest first.
    var queued: [(port: UInt64, key: UInt64)] = []
    var listeners: [Listener] = []
    var signals = 0
    var register: UInt16 = 1
    /// What firmware says of the device's interrupt.
    var wiring: I2CHIDInterruptWiring

    init(_ configuration: SimulatedI2CHIDConfiguration, activeLow: Bool) {
      pad = SimulatedI2CHIDDevice(configuration)
      self.activeLow = activeLow
      wiring = .gpio(
        controller: NodeHandle(rawValue: GPIOInterruptTests.controllerNode)!, activeLow: activeLow)
      sync()
    }

    /// The wire: the device holds the pin at its active level while it has
    /// something to be read, and at the other level otherwise.
    func sync() { gpio.drive(line: GPIOInterruptTests.pin, high: pad.interruptAsserted != activeLow) }
    func events() -> [InputEvent] { listeners.last?.events() ?? [] }
  }

  struct ControllerEnvironment: PL061Environment {
    let board: Board
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .success(board.gpio)
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
      .success(
        InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: board.controllerLine))
    }
    func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
      board.queued.append((port, key))
      return .success(())
    }
  }

  /// The device on its bus; the pin follows the device after every
  /// transaction, as the wire does.
  struct WiredBus: I2CDeviceEndpoint {
    let board: Board
    func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError> {
      let answer = board.pad.transfer(write: write, readLength: readLength)
      board.sync()
      return answer
    }
  }

  private struct Bench {
    static let port: UInt64 = 70
    static let key: UInt64 = 71
    let board: Board
    let controller: PL061Driver
    let controllerManager: Manager
    let manager: Manager
    var driver: I2CHIDDriver

    struct DeviceEnvironment: I2CHIDEnvironment {
      let board: Board
      let controller: PL061Driver
      func descriptorRegister(_ slot: DeviceSlotHandle) -> Result<UInt16, DriverError> {
        .success(board.register)
      }
      func interrupt(_ slot: DeviceSlotHandle) -> Result<I2CHIDInterruptWiring, DriverError> {
        .success(board.wiring)
      }
      /// The driver's port: time passes until the device raises its line,
      /// the controller's driver serves its interrupt, and the notification
      /// it queues for the line is what the wait returns with.
      func awaitInterrupt(milliseconds: UInt32) -> Bool {
        guard Wire(model: board.pad).awaitInterrupt(milliseconds: milliseconds) else {
          return false
        }
        Bench.serveController(board, controller)
        guard let index = board.queued.firstIndex(where: { $0.port == port && $0.key == key })
        else { return false }
        board.queued.remove(at: index)
        return true
      }
      func timestampNanoseconds() -> UInt64 { board.pad.milliseconds * 1_000_000 }
      func inputStream() throws(DriverError) -> InputReportWriter {
        let listener = Listener()
        board.listeners.append(listener)
        return listener.memory.writer()
      }
      func signalInput() { board.signals += 1 }
      func sensorStream() throws(DriverError) -> SensorSampleWriter {
        throw .unsupported("the device is not a sensor hub")
      }
      func signalSensors() {}
    }

    init(
      _ configuration: SimulatedI2CHIDConfiguration = Fixtures.touchpadDevice(),
      activeLow: Bool = true
    ) {
      let board = Board(configuration, activeLow: activeLow)
      self.board = board
      controller = PL061Driver(environment: ControllerEnvironment(board: board), port: 60, key: 61)
      controllerManager = Manager(
        id: GPIOInterruptTests.controllerNode, provider: 1,
        properties: ["dt.compatible": .string("arm,pl061")])
      manager = Manager(
        id: 9, provider: 4,
        properties: ["acpi.hid": .string("SYNA7DB5"), "acpi.cid": .string("PNP0C50")])
      driver = I2CHIDDriver(
        environment: DeviceEnvironment(board: board, controller: controller), port: Self.port,
        key: Self.key)
      let controllerManager = controllerManager
      manager.offers = { family, node in
        switch (family, node) {
        case ("I2C", 4): return WiredBus(board: board)
        case ("GPIO", GPIOInterruptTests.controllerNode):
          // The manager scopes the controller to the device's one line.
          guard let lines = controllerManager.registered?.implementation as? any GPIOController
          else { return nil }
          return GPIOScopedLine(controller: lines, line: GPIOInterruptTests.pin)
        default: return nil
        }
      }
    }

    func startController() async throws {
      try await controller.start(context: DriverContext(backend: controllerManager), restart: nil)
        .get()
    }
    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    /// A driver process that replaces the one that ran `driver`.
    mutating func replaceDriver() {
      driver = I2CHIDDriver(
        environment: DeviceEnvironment(board: board, controller: controller), port: Self.port,
        key: Self.key)
    }
    var lines: any GPIOController {
      get throws { try XCTUnwrap(controllerManager.registered?.implementation as? any GPIOController) }
    }
    /// Whether the controller would interrupt for the device's line.
    var lineEnabled: Bool { board.gpio.enabledLines & 1 << UInt8(GPIOInterruptTests.pin) != 0 }

    /// What the kernel does while the controller holds its interrupt up.
    static func serveController(_ board: Board, _ controller: PL061Driver) {
      board.sync()
      var turns = 0
      while board.gpio.interruptAsserted, turns < 64 {
        let before = board.controllerLine.completions
        controller.interruptDelivered()
        turns += 1
        if board.controllerLine.completions == before { break }
      }
    }

    /// Runs the machine until nothing is owed: the controller's interrupt
    /// is served, and each notification it queues for the device's line is
    /// a delivery to the HID driver. Returns how many of those there were.
    @discardableResult func run() -> Int {
      var deliveries = 0
      while deliveries < 4096 {
        Self.serveController(board, controller)
        guard !board.queued.isEmpty else { break }
        let owed = board.queued
        board.queued = []
        for notification in owed {
          XCTAssertEqual(notification.port, Self.port)
          XCTAssertEqual(notification.key, Self.key)
          driver.interruptDelivered()
          deliveries += 1
        }
      }
      return deliveries
    }
  }

  func testReportsArriveThroughTheControllersLineAtEitherPolarity() async throws {
    for activeLow in [true, false] {
      let bench = Bench(activeLow: activeLow)
      try await bench.startController()
      try await bench.start().get()
      // The bus came from the provider, the line from the controller firmware named.
      XCTAssertEqual(bench.manager.connections.map(\.family), ["I2C", "GPIO"])
      XCTAssertEqual(bench.manager.connections.map(\.node), [4, GPIOInterruptTests.controllerNode])
      XCTAssertFalse(bench.board.gpio.isOutput(line: GPIOInterruptTests.pin))
      // Bring-up left nothing owed: the device is quiet and its line armed.
      XCTAssertFalse(bench.board.pad.interruptAsserted)
      XCTAssertTrue(bench.lineEnabled)
      XCTAssertEqual(bench.run(), 0)

      let reports = (0..<5).map { Fixtures.touch(x: 100 + $0, y: 50, scan: 10 * $0) }
      for report in reports {
        bench.board.pad.advance(milliseconds: 8)
        bench.board.pad.input(report)
        XCTAssertEqual(bench.run(), 1, "active low \(activeLow)")
        XCTAssertTrue(bench.lineEnabled)
      }
      XCTAssertEqual(bench.board.events().map(\.report), reports)
      XCTAssertEqual(bench.board.pad.findings, [])
      XCTAssertEqual(bench.board.gpio.findings, [])
    }
  }

  func testReportsQueuedBehindOneAnotherAreAllReadWhileTheLevelHolds() async throws {
    let bench = Bench()
    try await bench.startController()
    try await bench.start().get()
    let reports = (0..<7).map { Fixtures.touch(x: $0, y: 1, scan: $0) }
    for report in reports { bench.board.pad.input(report) }
    // One read per delivery, and the level that still holds asks again.
    XCTAssertEqual(bench.run(), reports.count)
    XCTAssertEqual(bench.board.events().map(\.report), reports)
    XCTAssertFalse(bench.board.pad.interruptAsserted)
    XCTAssertEqual(bench.board.pad.findings, [])
  }

  func testStartFailsWhenTheControllerOffersNoLine() async {
    // The controller's driver is not running: nothing offers the family.
    let bench = Bench()
    let result = await bench.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(bench.manager.registered)
    XCTAssertEqual(bench.board.pad.transactions, 0)
  }

  func testStartThatFailsGivesTheLineBack() async throws {
    var stuck = Fixtures.touchpadDevice()
    stuck.resetMilliseconds = 1 << 40
    let bench = Bench(stuck)
    try await bench.startController()
    let result = await bench.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(bench.manager.registered)
    XCTAssertFalse(bench.lineEnabled)
    // The line's interrupt is free again.
    _ = try bench.lines.interrupt(line: GPIOInterruptTests.pin, trigger: .levelLow).get()
  }

  func testStopGivesTheLineBackAndANewStartTakesItAgain() async throws {
    var bench = Bench()
    try await bench.startController()
    try await bench.start().get()
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertFalse(bench.lineEnabled)
    // Nothing reaches the stopped driver, whatever the device does.
    bench.board.pad.input(Fixtures.touch(x: 1, y: 1, scan: 1))
    XCTAssertEqual(bench.run(), 0)

    bench.replaceDriver()
    try await bench.start().get()
    let touch = Fixtures.touch(x: 2, y: 2, scan: 2)
    bench.board.pad.input(touch)
    bench.run()
    XCTAssertEqual(bench.board.events().map(\.report), [touch])
    XCTAssertEqual(bench.board.gpio.findings, [])
  }

  func testLineLeftClaimedByADriverThatDiedIsTakenOver() async throws {
    var bench = Bench()
    try await bench.startController()
    try await bench.start().get()
    // The process dies with a delivery it never completed: the line is
    // claimed, bound to a port that is gone, and masked.
    bench.board.pad.input(Fixtures.touch(x: 1, y: 1, scan: 1))
    Bench.serveController(bench.board, bench.controller)
    bench.board.queued = []
    XCTAssertFalse(bench.lineEnabled)

    bench.replaceDriver()
    try await bench.start().get()
    XCTAssertTrue(bench.lineEnabled)
    let touch = Fixtures.touch(x: 3, y: 3, scan: 3)
    bench.board.pad.input(touch)
    bench.run()
    XCTAssertEqual(bench.board.events().map(\.report), [touch])
  }

  func testTouchWhileSuspendedStaysMaskedAtTheLineUntilResume() async throws {
    let bench = Bench()
    try await bench.startController()
    try await bench.start().get()
    try await bench.driver.suspend(target: .standby).get()
    let touch = Fixtures.touch(x: 9, y: 9, scan: 1)
    bench.board.pad.input(touch)
    // Delivered once and not completed: the controller keeps the line off,
    // so a level nobody reads cannot interrupt for ever.
    XCTAssertEqual(bench.run(), 1)
    XCTAssertFalse(bench.lineEnabled)
    XCTAssertEqual(bench.run(), 0)
    XCTAssertEqual(bench.board.events().count, 0)

    try await bench.driver.resume().get()
    XCTAssertEqual(bench.board.events().map(\.report), [touch])
    XCTAssertTrue(bench.lineEnabled)
    let next = Fixtures.touch(x: 10, y: 9, scan: 2)
    bench.board.pad.input(next)
    XCTAssertEqual(bench.run(), 1)
    XCTAssertEqual(bench.board.events().map(\.report), [next])
    XCTAssertEqual(bench.board.pad.findings, [])
  }

  func testStopSucceedsWhenTheControllerIsGone() async throws {
    let bench = Bench()
    try await bench.startController()
    try await bench.start().get()
    bench.board.gpio.remove()
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertTrue(bench.board.pad.asleep)
  }

  func testDeviceWiredToTheInterruptControllerAsksForNoLine() async throws {
    let bench = Bench()
    try await bench.startController()
    let kernel = DriverTests.Line()
    bench.board.wiring = .slot(
      InterruptSource(interrupt: InterruptHandle(rawValue: 8)!, backend: kernel))
    // Nothing on this board delivers that interrupt, so bring-up gives up;
    // what matters is where the driver went for it.
    let result = await bench.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertEqual(bench.manager.connections.map(\.family), ["I2C"])
    XCTAssertEqual(kernel.bound?.port, Bench.port)
    XCTAssertFalse(bench.lineEnabled)
  }
}
