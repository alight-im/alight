import FirmwareUpdateDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbDfu
import UsbDfuSimulation
import UsbHost
import UsbHostDriver
import UsbSimulation
import XCTest

/// The class driver as DeviceKit runs it: started through a `DriverContext`
/// on the node the USB core publishes for the DFU interface, with the
/// manager's, the USB host's and the client's sides recorded.
final class NodeDriverTests: XCTestCase {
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

  /// The `UsbDevice` endpoint of an interface node, as the xHCI driver
  /// offers it.
  final class Link: UsbDeviceEndpoint, @unchecked Sendable {
    let bus: SimulatedBus
    let device: UsbDeviceInfo
    let scope: UsbRingScope
    var opened: UInt16?
    var closed = 0
    var signals = 0
    var frozen = false
    init(bus: SimulatedBus, device: UsbDeviceInfo, scope: UsbRingScope) {
      self.bus = bus
      self.device = device
      self.scope = scope
    }
    func open(ring: UsbRingMapping, region: UsbTransferRegion) -> Result<UInt16, DriverError> {
      switch bus.host.open(device: device, scope: scope, ring: ring.words, region: region) {
      case .failure(let error): return .failure(error)
      case .success(let session):
        bus.sessions[session.id] = session
        opened = session.id
        return .success(session.id)
      }
    }
    func requestsWaiting(session: UInt16) -> Result<Void, DriverError> {
      guard bus.sessions[session] != nil else { return .failure(.deviceRemoved) }
      signals += 1
      return .success(())
    }
    func close(session: UInt16) {
      closed += 1
      guard let open = bus.sessions.removeValue(forKey: session) else { return }
      bus.host.close(open)
    }
  }

  /// The driver process around the driver.
  final class Environment: UsbDfuEnvironment, @unchecked Sendable {
    let bus: SimulatedBus
    weak var link: Link?
    let ring = RingMemory()
    var region: UnsafeMutableRawBufferPointer?
    var deadline: UInt64?
    var changes = 0
    var releases = 0
    private var seen = 0

    init(bus: SimulatedBus) { self.bus = bus }
    deinit { region?.deallocate() }

    func sessionMemory(regionBytes count: Int) -> Result<UsbDfuSessionMemory, DriverError> {
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      region?.deallocate()
      region = bytes
      return .success(
        UsbDfuSessionMemory(ring: UsbRingMapping(ring.view), region: UsbTransferRegion(bytes)))
    }
    /// Signalled when the driver had asked the host for something; quiet
    /// for the whole time otherwise.
    func awaitSession(milliseconds: UInt32) -> Bool {
      guard let link, !link.frozen else { return false }
      if link.signals != seen {
        seen = link.signals
        for _ in 0..<4 { try? bus.turn() }
        return true
      }
      let until = bus.model.clock.microseconds + UInt64(milliseconds) * 1000
      while bus.model.clock.microseconds < until { try? bus.turn(microseconds: 500) }
      return false
    }
    func setDeadline(milliseconds: UInt32) {
      deadline = bus.model.clock.microseconds + UInt64(milliseconds) * 1000
    }
    func updateChanged() { changes += 1 }
    func released() { releases += 1 }
  }

  /// The manager's side of the bootstrap channel for the interface's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let link: Link?
    var registered: (family: String, endpoint: any FirmwareUpdateEndpoint)?
    var refuseRegistration = false

    init(properties: [String: PropertyValue], link: Link?) {
      info = NodeInfo(
        id: 9, stableID: StableNodeID(high: 1, low: 2), name: "interface", provider: 4,
        families: ["UsbDevice"], properties: properties, state: .starting, powerState: .on,
        driver: nil)
      self.link = link
    }
    func node() -> NodeInfo { info }
    func slot() -> DeviceSlotHandle? { nil }
    func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
    func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
      .failure(.firmwareMissing(name))
    }
    func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
      .failure(.invalidRequest("the driver publishes no children"))
    }
    func unpublish(child: NodeHandle) {}
    func setProperty(key: String, value: PropertyValue) {}
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      guard !refuseRegistration, node.rawValue == info.id,
        let endpoint = implementation as? any FirmwareUpdateEndpoint
      else { return .failure(.invalidRequest("not registered")) }
      registered = (family, endpoint)
      return .success(FamilyEndpoint(rawValue: node.rawValue)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      guard family == "UsbDevice", node.rawValue == info.id, let link else {
        return .failure(.unsupported("node offers no \(family)"))
      }
      return .success(link)
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { Silent() }
    func log() -> any DriverLog { Silent() }
  }

  /// One driver on the device that is on the bus now.
  final class Bench {
    let device: SimulatedDfuDevice
    let bus: SimulatedBus
    let link: Link
    let environment: Environment
    let manager: Manager
    let driver: UsbDfuNodeDriver
    private var stopped = false

    convenience init(_ options: SimulatedDfuDevice.Options = .init(), firmware: [UInt8] = [1, 2, 3, 4])
      throws
    {
      let device = SimulatedDfuDevice(options, firmware: firmware)
      try self.init(device: device, bus: SimulatedBus { $0.attach(device, port: 1) })
    }

    init(
      device: SimulatedDfuDevice, bus: SimulatedBus, interface: UInt8? = nil,
      scope: UsbRingScope? = nil
    ) throws {
      self.device = device
      self.bus = bus
      let info = try XCTUnwrap(bus.device(port: 1))
      let number = interface ?? device.dfuInterface
      link = Link(bus: bus, device: info, scope: scope ?? .interfaces([number]))
      let described = try XCTUnwrap(
        info.interfaces.first { $0.properties["usb.interfaceNumber"]?.numeric == UInt64(number) })
      environment = Environment(bus: bus)
      environment.link = link
      manager = Manager(properties: described.properties, link: link)
      driver = UsbDfuNodeDriver(environment: environment)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var endpoint: (any FirmwareUpdateEndpoint)? { manager.registered?.endpoint }
    var phase: FirmwareUpdatePhase? { try? endpoint?.state().get().phase }

    /// One turn of every loop, as the signals would run them. The manager
    /// stops the driver of a node whose device left.
    func turn() async throws {
      try bus.turn()
      if !stopped, let session = link.opened, bus.sessions[session] == nil {
        stopped = true
        _ = await driver.stop(reason: .removed)
        return
      }
      driver.sessionSignalled()
      if let due = environment.deadline, bus.model.clock.microseconds >= due {
        environment.deadline = nil
        driver.deadlinePassed()
      }
    }
    @discardableResult
    func run(turns: Int = 4000, until finished: () -> Bool) async throws -> Bool {
      for _ in 0..<turns {
        if finished() { return true }
        try await turn()
      }
      return finished()
    }

    func write(_ image: [UInt8], target: UInt8 = 0) async throws -> FirmwareUpdatePhase? {
      let endpoint = try XCTUnwrap(endpoint)
      try endpoint.beginWrite(target: target, bytes: UInt64(image.count)).get()
      var at = 0
      try await run {
        if at < image.count, case .success(let taken) = endpoint.write(Array(image[at...])) {
          at += taken
        }
        return self.phase != .writing && self.phase != .committing
      }
      return phase
    }

    func assertClean(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertEqual(bus.model.findings, [], file: file, line: line)
      XCTAssertEqual(device.protocolErrors, [], file: file, line: line)
    }
  }

  private func upgradeMode(_ change: (inout SimulatedDfuDevice.Options) -> Void = { _ in })
    -> SimulatedDfuDevice.Options
  {
    var options = SimulatedDfuDevice.Options()
    options.startsInUpgradeMode = true
    change(&options)
    return options
  }

  // MARK: Matching

  func testProbeAcceptsTheNodesItsManifestMatches() async throws {
    let bench = try Bench()
    let accepted = await bench.driver.probe(node: bench.manager.info)
    guard case .accept = accepted else { return XCTFail("\(accepted)") }
    XCTAssertTrue(
      UsbDfuNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(bench.manager.info.properties)
      })
    // The vendor interface beside it is not for this driver.
    let other = try Bench(device: bench.device, bus: bench.bus, interface: 0)
    let declined = await other.driver.probe(node: other.manager.info)
    guard case .decline = declined else { return XCTFail("\(declined)") }
    XCTAssertFalse(
      UsbDfuNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(other.manager.info.properties)
      })
    let refused = await other.start()
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertNil(other.link.opened)
  }

  // MARK: The whole way

  /// What the update service does with a device it finds running: asks
  /// it into its update mode, writes to the node that appears then, and
  /// finds the device running again.
  func testADeviceIsUpdatedThroughItsNodes() async throws {
    let running = try Bench()
    guard case .success = await running.start() else { return XCTFail("not started") }
    let first = try XCTUnwrap(running.endpoint)
    XCTAssertEqual(running.manager.registered?.family, FirmwareUpdateFamily.familyName)
    XCTAssertEqual(first.description.mode, .application)
    XCTAssertEqual(first.description.vendor, UInt32(running.device.vendor))
    XCTAssertEqual(first.description.product, UInt32(running.device.product))
    XCTAssertTrue(first.description.canWrite)
    guard case .failure(.invalidRequest) = first.beginWrite(target: 0, bytes: 4) else {
      return XCTFail("an image written to a running device")
    }

    try first.prepare().get()
    try await running.run { running.bus.sessions.isEmpty }
    try await running.run(turns: 40) { false }
    XCTAssertEqual(try first.state().get().phase, .entering)
    XCTAssertEqual(running.environment.releases, 1)
    XCTAssertEqual(running.device.mode, .upgrade)
    guard case .failure(.deviceRemoved) = first.prepare() else {
      return XCTFail("a device that left asked again")
    }

    let upgrade = try Bench(device: running.device, bus: running.bus)
    guard case .success = await upgrade.start() else { return XCTFail("not started") }
    let second = try XCTUnwrap(upgrade.endpoint)
    XCTAssertEqual(second.description.mode, .update)
    XCTAssertNotEqual(second.description.product, first.description.product)
    XCTAssertEqual(second.description.targets, 1)
    let image = pattern(9000, seed: 7)
    let written = try await upgrade.write(image)
    XCTAssertEqual(written, .written(restarts: true))
    XCTAssertGreaterThan(upgrade.environment.changes, 0)
    try await upgrade.run { upgrade.bus.sessions.isEmpty }
    try await upgrade.run(turns: 40) { false }
    // What it came to is still read after the device left.
    let state = try second.state().get()
    XCTAssertEqual(state.phase, .written(restarts: true))
    XCTAssertEqual(state.bytesWritten, UInt64(image.count))
    XCTAssertEqual(upgrade.device.mode, .runtime)
    XCTAssertEqual(upgrade.device.images[0], image)

    let again = try Bench(device: running.device, bus: running.bus)
    guard case .success = await again.start() else { return XCTFail("not started") }
    XCTAssertEqual(again.endpoint?.description.mode, .application)
    again.assertClean()
  }

  func testAnImageIsReadThroughTheEndpoint() async throws {
    let image = pattern(20_000, seed: 3)
    let bench = try Bench(upgradeMode(), firmware: image)
    guard case .success = await bench.start() else { return XCTFail("not started") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    XCTAssertTrue(endpoint.description.canRead)
    try endpoint.beginRead(target: 0).get()
    var read: [UInt8] = []
    try await bench.run {
      if case .success(let bytes) = endpoint.read(atMost: 4096) { read += bytes }
      return bench.phase == .readFinished
    }
    while case .success(let bytes) = endpoint.read(atMost: 4096), !bytes.isEmpty { read += bytes }
    XCTAssertEqual(read, image)
    XCTAssertEqual(try endpoint.state().get().bytesRead, UInt64(image.count))
    bench.assertClean()
  }

  /// The device's time is asked of the environment, and kept.
  func testTheDeviceIsGivenItsTimeThroughTheEnvironment() async throws {
    let bench = try Bench(upgradeMode {
      $0.manifestationTolerant = true
      $0.blockMilliseconds = 5
      $0.manifestMilliseconds = 25
    })
    guard case .success = await bench.start() else { return XCTFail("not started") }
    let image = pattern(4000, seed: 1)
    let written = try await bench.write(image)
    XCTAssertEqual(written, .written(restarts: false))
    XCTAssertEqual(bench.device.images[0], image)
    // A request while the device is busy is a breach it records.
    bench.assertClean()
  }

  // MARK: Start

  /// A device another driver's process left busy in the middle of an
  /// image is waited for and brought to where it takes one.
  func testStartWaitsForADeviceLeftBusy() async throws {
    let options = upgradeMode {
      $0.manifestationTolerant = true
      $0.blockMilliseconds = 30
    }
    let first = try Bench(options)
    guard case .success = await first.start() else { return XCTFail("not started") }
    try XCTUnwrap(first.endpoint).beginWrite(target: 0, bytes: 5000).get()
    _ = try XCTUnwrap(first.endpoint).write(pattern(5000, seed: 1)).get()
    try await first.run { first.device.blocksTaken == 1 }
    _ = await first.driver.stop(reason: .unbind)
    XCTAssertEqual(first.link.closed, 1)
    XCTAssertEqual(first.environment.releases, 1)

    let second = try Bench(device: first.device, bus: first.bus)
    let result = await second.start()
    guard case .success = result else { return XCTFail("\(result)") }
    XCTAssertEqual(second.device.state, 2)
    XCTAssertEqual(second.phase, .idle)
    let image = pattern(1500, seed: 2)
    let written = try await second.write(image)
    XCTAssertEqual(written, .written(restarts: false))
    XCTAssertEqual(second.device.images[0], image)
    second.assertClean()
  }

  func testStartFailuresGiveBackWhatWasTaken() async throws {
    // A device that answers nothing.
    let silent = try Bench(upgradeMode())
    silent.link.frozen = true
    let unanswered = await silent.start()
    guard case .failure(.deviceNotResponding) = unanswered else { return XCTFail("\(unanswered)") }
    XCTAssertEqual(silent.link.closed, 1)
    XCTAssertEqual(silent.environment.releases, 1)
    XCTAssertNil(silent.endpoint)

    // A manager that refuses the registration.
    let refused = try Bench(upgradeMode())
    refused.manager.refuseRegistration = true
    guard case .failure = await refused.start() else { return XCTFail("registered") }
    XCTAssertEqual(refused.link.closed, 1)
    XCTAssertEqual(refused.environment.releases, 1)
    XCTAssertTrue(refused.bus.sessions.isEmpty)

    // A node that does not reach the interface it names.
    let bench = try Bench()
    let narrow = try Bench(device: bench.device, bus: bench.bus, scope: .interfaces([0]))
    guard case .failure(.unsupported) = await narrow.start() else { return XCTFail("started") }
    XCTAssertNil(narrow.link.opened)

    // Started twice.
    guard case .success = await bench.start() else { return XCTFail("not started") }
    guard case .failure(.invalidRequest) = await bench.start() else { return XCTFail("twice") }
  }

  // MARK: Lifecycle

  func testSuspendIsRefusedWhileAnUpdateIsUnderWay() async throws {
    let bench = try Bench(upgradeMode {
      $0.manifestationTolerant = true
      $0.blockMilliseconds = 2
    })
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .off) else {
      return XCTFail("suspended before start")
    }
    guard case .success = await bench.start() else { return XCTFail("not started") }
    let endpoint = try XCTUnwrap(bench.endpoint)

    guard case .success = await bench.driver.suspend(target: .off) else {
      return XCTFail("not suspended")
    }
    guard case .failure(.invalidRequest) = endpoint.beginWrite(target: 0, bytes: 10) else {
      return XCTFail("an update begun on a suspended device")
    }
    guard case .success = await bench.driver.resume() else { return XCTFail("not resumed") }
    guard case .failure(.invalidRequest) = await bench.driver.resume() else {
      return XCTFail("resumed twice")
    }

    try endpoint.beginWrite(target: 0, bytes: 6000).get()
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .off) else {
      return XCTFail("suspended in the middle of an update")
    }
    let image = pattern(6000, seed: 1)
    var at = 0
    try await bench.run {
      if at < image.count, case .success(let taken) = endpoint.write(Array(image[at...])) {
        at += taken
      }
      return bench.phase == .written(restarts: false)
    }
    XCTAssertEqual(bench.device.images[0], image)
    guard case .success = await bench.driver.suspend(target: .off) else {
      return XCTFail("not suspended after the update")
    }
    bench.assertClean()
  }

  func testPrepareForRemovalEndsNewWorkAndStopGivesEverythingBack() async throws {
    let bench = try Bench(upgradeMode())
    guard case .success = await bench.start() else { return XCTFail("not started") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    XCTAssertFalse(bench.driver.diagnostics(topic: "").isEmpty)
    guard case .success = await bench.driver.prepareForRemoval() else { return XCTFail("refused") }
    guard case .failure(.deviceRemoved) = endpoint.beginWrite(target: 0, bytes: 10) else {
      return XCTFail("an update begun on a device about to leave")
    }
    guard case .success = await bench.driver.stop(reason: .removed) else { return XCTFail("stop") }
    guard case .success = await bench.driver.stop(reason: .removed) else { return XCTFail("stop") }
    XCTAssertEqual(bench.link.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertTrue(bench.bus.sessions.isEmpty)
    guard case .failure(.deviceRemoved) = endpoint.beginRead(target: 0) else {
      return XCTFail("a stopped driver's endpoint answered")
    }
    // The signals of a stopped driver touch nothing.
    bench.driver.sessionSignalled()
    bench.driver.deadlinePassed()
    XCTAssertEqual(bench.link.closed, 1)
  }

  /// An update under way when the removal is announced runs to its end.
  func testAnUpdateUnderWayOutlivesTheAnnouncedRemoval() async throws {
    let bench = try Bench(upgradeMode { $0.manifestationTolerant = true })
    guard case .success = await bench.start() else { return XCTFail("not started") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    let image = pattern(5000, seed: 1)
    try endpoint.beginWrite(target: 0, bytes: 5000).get()
    guard case .success = await bench.driver.prepareForRemoval() else { return XCTFail("refused") }
    var at = 0
    try await bench.run {
      if at < image.count, case .success(let taken) = endpoint.write(Array(image[at...])) {
        at += taken
      }
      return bench.phase == .written(restarts: false)
    }
    XCTAssertEqual(bench.device.images[0], image)
    bench.assertClean()
  }
}
