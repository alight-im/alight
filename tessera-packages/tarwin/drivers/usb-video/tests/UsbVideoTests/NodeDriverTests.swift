import CameraDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbVideo
import UsbVideoSimulation
import UsbDeviceRing
import UsbHost
import UsbHostDriver
import UsbSimulation
import XCTest

/// The class driver as DeviceKit runs it: started through a `DriverContext`
/// on the node the USB core publishes for the camera's VideoControl
/// interface, with the manager's, the USB host's and the clients' sides
/// recorded.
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

  /// The simulated bus and the USB host driver's side of it.
  final class Bus: @unchecked Sendable {
    let camera: SimulatedCamera
    let model = SimulatedXHCI()
    let controller: XHCIController
    let host: UsbDeviceRingHost
    let info: UsbDeviceInfo
    var sessions: [UInt16: UsbDeviceRingSession] = [:]
    var opened = 0
    var closed = 0
    var signals = 0
    /// The device answers nothing while set.
    var frozen = false
    let clockOffset: UInt64 = 3_000_000_000
    var now: UInt64 { clockOffset + model.clock.microseconds * 1000 }

    init(_ options: SimulatedCamera.Options) throws {
      camera = SimulatedCamera(options)
      model.attach(camera, port: 1)
      controller = try XCTUnwrap(
        try? XHCIController(registers: model, memory: model, delay: model))
      var found: UsbDeviceInfo?
      for _ in 0..<64 where found == nil {
        for event in try controller.service().get().events {
          if case .attached(let info) = event { found = info }
        }
        model.advance(microseconds: 1000)
      }
      info = try XCTUnwrap(found)
      host = UsbDeviceRingHost(controller: controller)
    }

    /// One turn of the USB host's loop and of the bus.
    func turn() {
      guard !frozen else { return }
      for session in sessions.values { _ = host.pump(session) }
      if let serviced = try? controller.service().get() {
        _ = host.deliver(serviced.completions)
      }
      for session in sessions.values { _ = host.pump(session) }
      model.advance(microseconds: 125)
    }
  }

  /// The `UsbDevice` endpoint of an interface node, as the xHCI driver
  /// offers it, over the bench's host.
  final class Link: UsbDeviceEndpoint, @unchecked Sendable {
    let bus: Bus
    let device: UsbDeviceInfo
    let scope: UsbRingScope
    var refuse = false
    init(bus: Bus, scope: UsbRingScope) {
      self.bus = bus
      device = bus.info
      self.scope = scope
    }
    func open(ring: UsbRingMapping, region: UsbTransferRegion) -> Result<UInt16, DriverError> {
      if refuse { return .failure(.outOfMemory) }
      switch bus.host.open(device: device, scope: scope, ring: ring.words, region: region) {
      case .failure(let error): return .failure(error)
      case .success(let session):
        bus.sessions[session.id] = session
        bus.opened += 1
        return .success(session.id)
      }
    }
    func requestsWaiting(session: UInt16) -> Result<Void, DriverError> {
      guard bus.sessions[session] != nil else { return .failure(.deviceRemoved) }
      bus.signals += 1
      return .success(())
    }
    func close(session: UInt16) {
      guard let open = bus.sessions.removeValue(forKey: session) else { return }
      bus.host.close(open)
      bus.closed += 1
    }
  }

  /// The driver process around the driver, and the clients' ends of the
  /// streams.
  final class Environment: UsbVideoEnvironment, @unchecked Sendable {
    let bus: Bus
    let usbRing = Words(ring: 64)
    var clients: [StreamClient] = []
    var regionBytes: UnsafeMutableRawBufferPointer?
    var regionAsked = 0
    var clientSignals: [Int: Int] = [:]
    var changes = 0
    var releases = 0
    var refuseStreams = false
    /// Hands the driver one stream's memory too few.
    var shortStreams = false

    init(bus: Bus) { self.bus = bus }
    deinit { regionBytes?.deallocate() }

    func sessionMemory(regionBytes count: Int) -> Result<UsbVideoSessionMemory, DriverError> {
      regionAsked = count
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      regionBytes?.deallocate()
      regionBytes = bytes
      return .success(
        UsbVideoSessionMemory(ring: UsbRingMapping(usbRing.view), region: UsbTransferRegion(bytes)))
    }
    func streams(_ streams: [UsbVideoStream], backlog: Int) -> Result<UsbVideoStreams, DriverError> {
      if refuseStreams { return .failure(.outOfMemory) }
      // The clients' ends, taken while the rings are fresh.
      clients = streams.map { _ in StreamClient(frameBytes: 1 << 20) }
      return .success(
        UsbVideoStreams(memory: Array(clients.map(\.memory).dropLast(shortStreams ? 1 : 0))))
    }
    func now() -> UInt64 { bus.now }
    func awaitSession(milliseconds: UInt32) -> Bool {
      guard !bus.frozen else { return false }
      bus.turn()
      return true
    }
    func signalClient(stream: Int) { clientSignals[stream, default: 0] += 1 }
    func endpointsChanged() { changes += 1 }
    func released() { releases += 1 }
  }

  /// The manager's side of the bootstrap channel for the interface's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let link: Link?
    var children: [UInt64: NodeDescriptionInput] = [:]
    var unpublished: [UInt64] = []
    var registered: [(node: UInt64, family: String, endpoint: any CameraEndpoint)] = []
    private var nextChild: UInt64 = 100
    /// Refuses the registration of this many endpoints in.
    var refuseRegistration: Int?
    var refusePublication: Int?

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
      if refusePublication == children.count + unpublished.count {
        return .failure(.outOfMemory)
      }
      nextChild += 1
      children[nextChild] = child
      return .success(NodeHandle(rawValue: nextChild)!)
    }
    func unpublish(child: NodeHandle) {
      guard children.removeValue(forKey: child.rawValue) != nil else { return }
      unpublished.append(child.rawValue)
      registered.removeAll { $0.node == child.rawValue }
    }
    func setProperty(key: String, value: PropertyValue) {}
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      guard refuseRegistration != registered.count, children[node.rawValue] != nil,
        let endpoint = implementation as? any CameraEndpoint
      else { return .failure(.invalidRequest("not registered")) }
      registered.append((node.rawValue, family, endpoint))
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

  final class Bench {
    let bus: Bus
    let link: Link
    let environment: Environment
    let manager: Manager
    let driver: UsbVideoNodeDriver
    let function: UsbVideoFunction
    var eachTurn: (() -> Void)?

    init(
      _ options: SimulatedCamera.Options = .init(), scope: UsbRingScope? = nil,
      interface: Int? = nil
    ) throws {
      bus = try Bus(options)
      function = try XCTUnwrap(
        UsbVideoFunction.functions(
          configuration: bus.info.configuration, bytes: bus.info.configurationBytes
        ).first)
      link = Link(bus: bus, scope: scope ?? .interfaces(function.interfaces))
      // The node as the USB core describes it.
      let wanted = UInt64(interface ?? Int(function.controlInterface))
      let described = try XCTUnwrap(
        bus.info.interfaces.first { $0.properties["usb.interfaceNumber"]?.numeric == wanted })
      environment = Environment(bus: bus)
      manager = Manager(properties: described.properties, link: link)
      driver = UsbVideoNodeDriver(environment: environment)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var endpoints: [any CameraEndpoint] { manager.registered.map(\.endpoint) }
    var client: StreamClient { environment.clients[0] }

    /// The clients' views of the buffers the driver set up.
    func attach() throws {
      for client in environment.clients {
        client.buffer = try XCTUnwrap(
          CameraBufferClient(
            header: client.header.view, frames: UnsafeRawBufferPointer(client.frames)))
      }
    }

    /// One turn of every loop, as the signals would run them.
    func turn() {
      bus.turn()
      driver.sessionSignalled()
      for endpoint in endpoints { _ = endpoint.streamWaiting() }
      for client in environment.clients {
        client.read()
        client.takeFrames()
      }
      eachTurn?()
    }
    @discardableResult func run(turns: Int = 4000, until finished: () -> Bool) -> Bool {
      for _ in 0..<turns {
        if finished() { return true }
        turn()
      }
      return finished()
    }

    @discardableResult func ask(
      _ make: (UInt32) -> CameraRequest,
      file: StaticString = #filePath, line: UInt = #line
    ) -> CameraStatus? {
      let client = self.client
      let tag = client.tag()
      XCTAssertTrue(client.send(make(tag)), file: file, line: line)
      run { client.replies[tag] != nil }
      XCTAssertNotNil(client.replies[tag], "no reply", file: file, line: line)
      return client.replies[tag]?.status
    }

    func assertClean(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertEqual(bus.model.findings, [], file: file, line: line)
      XCTAssertEqual(bus.camera.protocolErrors, [], file: file, line: line)
      for client in environment.clients { XCTAssertEqual(client.malformed, 0, file: file, line: line) }
    }
  }

  // MARK: Matching

  func testProbeAcceptsTheNodesItsManifestMatches() async throws {
    let bench = try Bench()
    let accepted = await bench.driver.probe(node: bench.manager.info)
    guard case .accept = accepted else { return XCTFail("\(accepted)") }
    XCTAssertTrue(
      UsbVideoNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(bench.manager.info.properties)
      })
    // A streaming interface's node is not the function's.
    let streaming = try Bench(interface: Int(bench.function.streams[0].interface))
    let declined = await streaming.driver.probe(node: streaming.manager.info)
    guard case .decline = declined else { return XCTFail("\(declined)") }
    let refused = await streaming.start()
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertEqual(streaming.bus.opened, 0)
  }

  // MARK: Start

  func testStartPublishesACameraForTheStream() async throws {
    for bulk in [false, true] {
      var options = SimulatedCamera.Options()
      options.bulk = bulk
      let bench = try Bench(options)
      let result = await bench.start()
      guard case .success = result else { return XCTFail("\(result)") }
      XCTAssertEqual(bench.manager.children.count, bench.function.streams.count)
      XCTAssertEqual(bench.manager.registered.count, bench.function.streams.count)
      XCTAssertTrue(bench.manager.registered.allSatisfy { $0.family == CameraFamily.familyName })
      let endpoint = try XCTUnwrap(bench.endpoints.first)
      // The camera is the function's stream, as the device describes it.
      XCTAssertEqual(
        endpoint.description.modes.map(\.width), bench.bus.camera.modes.map { UInt16($0.width) })
      XCTAssertTrue(endpoint.description.controls.contains { $0.control == .brightness })
      XCTAssertTrue(endpoint.description.controls.contains { $0.control == .pan })
      XCTAssertTrue(endpoint.description.controls.contains { $0.control == .tilt })
      let state = try endpoint.state().get()
      XCTAssertEqual(state.stream, .closed)
      XCTAssertEqual(state.controls[.brightness], 0)
      XCTAssertEqual(state.controls[.tilt], 0)
      // The region asked for is the one the function needs.
      XCTAssertEqual(
        bench.environment.regionAsked,
        UsbVideoDriver.regionBytes(function: bench.function, speed: bench.bus.info.speed))
      XCTAssertEqual(bench.bus.opened, 1)
      bench.assertClean()
    }
  }

  func testFramesAndControlsFlowThroughTheRegisteredEndpoint() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    try bench.attach()
    let client = bench.client
    XCTAssertEqual(bench.ask { .configure(small, tag: $0) }, .done)
    XCTAssertEqual(bench.ask { .start(tag: $0) }, .done)
    XCTAssertTrue(bench.run(turns: 40_000) { client.taken.count >= 6 })
    for (index, frame) in client.taken.enumerated() {
      XCTAssertTrue(frame.bytes == SimulatedCamera.frame(index + 1, mode: smallMode))
      // Stamped on the environment's clock.
      XCTAssertGreaterThan(frame.timestamp, bench.bus.clockOffset)
      XCTAssertLessThanOrEqual(frame.timestamp, bench.bus.now)
    }
    // The client was woken for its frames, not polled; so was the host.
    XCTAssertGreaterThanOrEqual(bench.environment.clientSignals[0] ?? 0, 6)
    XCTAssertGreaterThan(bench.bus.signals, 0)

    XCTAssertEqual(bench.ask { .setControl(.brightness, 12, tag: $0) }, .done)
    XCTAssertEqual(bench.ask { .setControl(.tilt, 3_600, tag: $0) }, .done)
    let state = try bench.endpoints[0].state().get()
    XCTAssertEqual(state.stream, .running)
    XCTAssertEqual(state.format, small)
    XCTAssertEqual(state.controls[.brightness], 12)
    XCTAssertEqual(state.controls[.tilt], 3_600)
    XCTAssertEqual(bench.bus.camera.panTiltPosition.tilt, 3_600)
    XCTAssertGreaterThanOrEqual(state.counters.frames, 6)
    // The camera's own shutter is told to the endpoint's client.
    bench.bus.camera.setPrivacy(true)
    XCTAssertTrue(bench.run { client.events.contains(.control(.privacyShutter, 1)) })
    XCTAssertEqual(bench.ask { .stop(tag: $0) }, .done)
    XCTAssertEqual(bench.ask { .close(tag: $0) }, .done)
    XCTAssertTrue(bench.driver.diagnostics(topic: "").hasPrefix("running"))
    bench.assertClean()
  }

  func testAStartThatFailsLeavesNothingBehind() async throws {
    // No UsbDevice on the node.
    do {
      let bench = try Bench()
      let orphan = Manager(properties: bench.manager.info.properties, link: nil)
      let result = await bench.driver.start(context: DriverContext(backend: orphan), restart: nil)
      guard case .failure = result else { return XCTFail("started without a USB device") }
      XCTAssertEqual(bench.environment.releases, 0)
    }
    // A node that does not reach the streaming interface.
    do {
      let bench = try Bench()
      let narrow = try Bench(scope: .interfaces([bench.function.controlInterface]))
      guard case .failure(.unsupported) = await narrow.start() else { return XCTFail("started") }
      XCTAssertEqual(narrow.bus.opened, 0)
    }
    // No stream memory, too little of it, no session, no node, no
    // registration, a silent device: each gives back what was taken.
    for failure in 0..<6 {
      let bench = try Bench()
      switch failure {
      case 0: bench.environment.refuseStreams = true
      case 1: bench.environment.shortStreams = true
      case 2: bench.link.refuse = true
      case 3: bench.manager.refusePublication = 0
      case 4: bench.manager.refuseRegistration = 0
      default: bench.bus.frozen = true
      }
      let result = await bench.start()
      guard case .failure(let error) = result else { return XCTFail("case \(failure) started") }
      if failure == 5 { XCTAssertEqual(error, .deviceNotResponding) }
      XCTAssertTrue(bench.manager.children.isEmpty, "case \(failure)")
      XCTAssertTrue(bench.manager.registered.isEmpty, "case \(failure)")
      XCTAssertEqual(bench.environment.releases, 1, "case \(failure)")
      XCTAssertEqual(bench.bus.opened, bench.bus.closed, "case \(failure)")
      XCTAssertTrue(bench.bus.sessions.isEmpty, "case \(failure)")
      XCTAssertEqual(bench.driver.diagnostics(topic: ""), "not started")
    }
  }

  func testStartingTwiceIsRefused() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard case .failure(.invalidRequest) = await bench.start() else {
      return XCTFail("started twice")
    }
    XCTAssertEqual(bench.bus.opened, 1)
    XCTAssertEqual(bench.manager.children.count, bench.function.streams.count)
  }

  // MARK: Stop, power, removal

  func testStopTakesTheEndpointAwayAndClosesTheSession() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoints = bench.endpoints
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("did not stop")
    }
    XCTAssertTrue(bench.manager.children.isEmpty)
    XCTAssertEqual(bench.manager.unpublished.count, endpoints.count)
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertGreaterThan(bench.environment.changes, 0)
    for endpoint in endpoints {
      guard case .failure(.deviceRemoved) = endpoint.state() else { return XCTFail("still answers") }
      guard case .failure(.deviceRemoved) = endpoint.streamWaiting() else {
        return XCTFail("still serves")
      }
    }
    // Stopping again is nothing; a signal after stop touches nothing.
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("second stop failed")
    }
    bench.driver.sessionSignalled()
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
  }

  func testSuspendStillsARunningStreamAndResumeCarriesItOn() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    try bench.attach()
    guard case .failure = await bench.driver.resume() else { return XCTFail("resumed while on") }
    guard case .failure = await bench.driver.suspend(target: .on) else {
      return XCTFail("suspended to on")
    }
    let client = bench.client
    XCTAssertEqual(bench.ask { .configure(small, tag: $0) }, .done)
    XCTAssertEqual(bench.ask { .start(tag: $0) }, .done)
    XCTAssertTrue(bench.run(turns: 40_000) { client.taken.count >= 2 })

    guard case .success = await bench.driver.suspend(target: .standby) else {
      return XCTFail("did not suspend")
    }
    let session = try XCTUnwrap(bench.bus.sessions.values.first)
    XCTAssertTrue(bench.run { session.outstanding == 0 })
    let still = client.taken.count
    bench.run(turns: 800) { false }
    XCTAssertEqual(client.taken.count, still)
    XCTAssertEqual(bench.manager.children.count, bench.function.streams.count)
    XCTAssertEqual(try bench.endpoints[0].state().get().stream, .running)

    guard case .success = await bench.driver.resume() else { return XCTFail("did not resume") }
    XCTAssertTrue(bench.run(turns: 40_000) { client.taken.count >= still + 3 })
    XCTAssertEqual(bench.bus.model.findings, [])
  }

  func testUnpluggingTakesTheEndpointAway() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoints = bench.endpoints
    let changes = bench.environment.changes
    bench.bus.model.detach(port: 1)
    XCTAssertTrue(
      bench.run {
        if case .failure(.deviceRemoved) = endpoints[0].state() { return true }
        return false
      })
    XCTAssertGreaterThan(bench.environment.changes, changes)
    XCTAssertTrue(bench.manager.children.isEmpty)
    guard case .failure(.deviceRemoved) = endpoints[0].streamWaiting() else {
      return XCTFail("still serves")
    }
    guard case .failure(.deviceRemoved) = await bench.driver.suspend(target: .standby) else {
      return XCTFail("suspended a device that is gone")
    }
    guard case .success = await bench.driver.stop(reason: .removed) else {
      return XCTFail("did not stop")
    }
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertTrue(bench.bus.sessions.isEmpty)
    XCTAssertEqual(bench.manager.unpublished.count, endpoints.count)
  }

  func testPreparingForRemovalQuietsTheFunction() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    try bench.attach()
    XCTAssertEqual(bench.ask { .configure(small, tag: $0) }, .done)
    XCTAssertEqual(bench.ask { .start(tag: $0) }, .done)
    let endpoints = bench.endpoints
    guard case .success = await bench.driver.prepareForRemoval() else {
      return XCTFail("did not prepare")
    }
    let session = try XCTUnwrap(bench.bus.sessions.values.first)
    XCTAssertTrue(bench.run { session.outstanding == 0 })
    guard case .failure(.deviceRemoved) = endpoints[0].state() else {
      return XCTFail("still answers")
    }
    guard case .success = await bench.driver.stop(reason: .removed) else {
      return XCTFail("did not stop")
    }
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertTrue(bench.manager.children.isEmpty)
  }
}
