import BluetoothTransport
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver
import UsbBluetooth
import UsbBluetoothSimulation
import UsbSimulation
import XCTest

/// The transport driver as DeviceKit runs it: started through a
/// `DriverContext` on the node the USB core publishes for the controller
/// (the device's node, or its interface's inside a composite device), with
/// the manager's, the USB host's and the service's sides recorded.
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
    let adapter: SimulatedBluetoothController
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

    init(_ options: SimulatedBluetoothController.Options) throws {
      adapter = SimulatedBluetoothController(options)
      model.attach(adapter, port: 1)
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

  /// The `UsbDevice` endpoint of a node, as the xHCI driver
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

  /// The driver process around the driver, and the service's end of the stream.
  final class Environment: UsbBluetoothEnvironment, @unchecked Sendable {
    let bus: Bus
    let usbRing = RingMemory()
    var streamRing: RingMemory?
    var client: StreamClient?
    var regionBytes: UnsafeMutableRawBufferPointer?
    var clientSignals = 0
    var changes = 0
    var releases = 0
    var refuseStream = false

    init(bus: Bus) { self.bus = bus }
    deinit { regionBytes?.deallocate() }

    func sessionMemory(regionBytes count: Int) -> Result<UsbBluetoothSessionMemory, DriverError> {
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      regionBytes?.deallocate()
      regionBytes = bytes
      return .success(
        UsbBluetoothSessionMemory(ring: UsbRingMapping(usbRing.view), region: UsbTransferRegion(bytes)))
    }
    func stream(backlog: Int) -> Result<UsbBluetoothStream, DriverError> {
      if refuseStream { return .failure(.outOfMemory) }
      let ring = RingMemory(count: UInt32(backlog))
      streamRing = ring
      // The client's ends, taken while the ring is fresh.
      client = StreamClient(ring: ring.view)
      return .success(UsbBluetoothStream(words: ring.view))
    }
    func awaitSession(milliseconds: UInt32) -> Bool {
      guard !bus.frozen else { return false }
      bus.turn()
      return true
    }
    func signalClient() { clientSignals += 1 }
    func transportChanged() { changes += 1 }
    func released() { releases += 1 }
  }

  /// The manager's side of the bootstrap channel for the controller's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let link: Link?
    var properties = [String: PropertyValue]()
    var registered: (family: String, endpoint: any BluetoothTransportEndpoint)?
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
    func setProperty(key: String, value: PropertyValue) { properties[key] = value }
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      guard !refuseRegistration, node.rawValue == info.id,
        let endpoint = implementation as? any BluetoothTransportEndpoint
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

  final class Bench {
    let bus: Bus
    let link: Link
    let environment: Environment
    let manager: Manager
    let driver: UsbBluetoothNodeDriver
    let function: UsbBluetoothFunction

    /// `interface` picks an interface's node instead of the one the
    /// controller is driven through.
    init(
      _ options: SimulatedBluetoothController.Options = .init(), scope: UsbRingScope? = nil,
      interface: Int? = nil
    ) throws {
      bus = try Bus(options)
      function = try XCTUnwrap(
        UsbBluetoothFunction.first(
          device: bus.info.descriptor, configuration: bus.info.configuration))
      // The node as the USB core describes it, with the reach it gives.
      let wanted = interface ?? (options.composite ? Int(function.interface) : nil)
      let properties: [String: PropertyValue]
      if let wanted {
        let described = try XCTUnwrap(
          bus.info.interfaces.first {
            $0.properties["usb.interfaceNumber"]?.numeric == UInt64(wanted)
          })
        properties = described.properties
        link = Link(bus: bus, scope: scope ?? .interfaces([UInt8(wanted)]))
      } else {
        properties = bus.info.node.properties
        link = Link(bus: bus, scope: scope ?? .device)
      }
      environment = Environment(bus: bus)
      manager = Manager(properties: properties, link: link)
      driver = UsbBluetoothNodeDriver(environment: environment)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var endpoint: (any BluetoothTransportEndpoint)? { manager.registered?.endpoint }
    var client: StreamClient { environment.client! }

    /// One turn of every loop, as the signals would run them.
    func turn() {
      bus.turn()
      driver.sessionSignalled()
      _ = endpoint?.streamWaiting()
      environment.client?.read()
      environment.client?.flush()
    }
    @discardableResult func run(turns: Int = 2000, until finished: () -> Bool) -> Bool {
      for _ in 0..<turns {
        if finished() { return true }
        turn()
      }
      return finished()
    }

    func assertClean(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertEqual(bus.model.findings, [], file: file, line: line)
      XCTAssertEqual(bus.adapter.protocolErrors, [], file: file, line: line)
    }
  }

  private typealias Controller = SimulatedBluetoothController
  private var composite: Controller.Options {
    var options = Controller.Options()
    options.composite = true
    return options
  }

  // MARK: Matching

  func testProbeAcceptsTheNodesItsManifestMatches() async throws {
    for options in [Controller.Options(), composite] {
      let bench = try Bench(options)
      let accepted = await bench.driver.probe(node: bench.manager.info)
      guard case .accept = accepted else { return XCTFail("\(accepted)") }
      XCTAssertTrue(
        UsbBluetoothNodeDriver.manifestEntry.matchDictionaries.contains {
          $0.matches(bench.manager.info.properties)
        })
    }
    // The interfaces of a device that is a controller are left to the
    // driver of the device's node, the voice interface included.
    for interface in 0...1 {
      let bench = try Bench(interface: interface)
      let declined = await bench.driver.probe(node: bench.manager.info)
      guard case .decline = declined else { return XCTFail("\(declined)") }
      let refused = await bench.start()
      guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
      XCTAssertEqual(bench.bus.opened, 0)
    }
    // Inside a composite device: not the device, not the interface in
    // front, and the voice interface starts nothing.
    let device = try Bench(composite)
    let whole = Manager(properties: device.bus.info.node.properties, link: device.link)
    guard case .decline = await device.driver.probe(node: whole.info) else {
      return XCTFail("took a composite device")
    }
    let other = try Bench(composite, interface: 0)
    guard case .decline = await other.driver.probe(node: other.manager.info) else {
      return XCTFail("took another function")
    }
    let voice = try Bench(composite, interface: 2)
    guard case .failure(.unsupported) = await voice.start() else {
      return XCTFail("started on the voice interface")
    }
    XCTAssertEqual(voice.bus.opened, 0)
  }

  // MARK: Start

  func testStartRegistersTheTransportAndPacketsFlow() async throws {
    for options in [Controller.Options(), composite] {
      let bench = try Bench(options)
      let result = await bench.start()
      guard case .success = result else { return XCTFail("\(result)") }
      let endpoint = try XCTUnwrap(bench.endpoint)
      XCTAssertEqual(bench.manager.registered?.family, BluetoothFamily.familyName)
      XCTAssertEqual(bench.bus.opened, 1)
      // The service brings the controller up through the transport.
      XCTAssertTrue(bench.client.send(.command, command(0x0c03)))
      XCTAssertTrue(bench.run { bench.client.events.count == 1 })
      XCTAssertTrue(bench.client.send(.command, command(0x1802, [1])))
      XCTAssertTrue(bench.run { bench.client.events.count == 2 })
      // The largest packet the transport says it takes that the
      // controller takes too.
      let payload = min(endpoint.description.dataPacketBytes - 4, Int(options.dataBytes))
      let packets = (0..<40).map { dataPacket($0 % 2 == 0 ? payload : $0, seed: $0) }
      var next = 0
      XCTAssertTrue(
        bench.run(turns: 20_000) {
          if next < packets.count, bench.client.send(.data, packets[next]) { next += 1 }
          return bench.client.data.count == packets.count
        })
      XCTAssertEqual(bench.bus.adapter.dataTaken, packets)
      XCTAssertEqual(bench.client.data, packets)
      XCTAssertTrue(bench.run { (try? endpoint.counters().get().dataPacketsSent) == 40 })
      let counters = try endpoint.counters().get()
      XCTAssertEqual(counters.commandsSent, 2)
      XCTAssertEqual(counters.dataPacketsReceived, 40)
      XCTAssertEqual(counters.packetsLost, 0)
      // Both peers were woken, not polled.
      XCTAssertGreaterThan(bench.bus.signals, 0)
      XCTAssertGreaterThan(bench.environment.clientSignals, 0)
      bench.assertClean()
    }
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
    // A node that does not reach the controller's interface, and one
    // that does not reach the device its commands are addressed to.
    do {
      let bench = try Bench(composite, scope: .interfaces([0]))
      guard case .failure(.unsupported) = await bench.start() else { return XCTFail("started") }
      XCTAssertEqual(bench.bus.opened, 0)
      let narrow = try Bench(scope: .interfaces([0]))
      guard case .failure(.unsupported) = await narrow.start() else { return XCTFail("started") }
      XCTAssertEqual(narrow.bus.opened, 0)
    }
    // No stream, no session, no registration: each gives back what was taken.
    for failure in 0..<3 {
      let bench = try Bench()
      switch failure {
      case 0: bench.environment.refuseStream = true
      case 1: bench.link.refuse = true
      default: bench.manager.refuseRegistration = true
      }
      let result = await bench.start()
      guard case .failure = result else { return XCTFail("case \(failure) started") }
      XCTAssertNil(bench.endpoint, "case \(failure)")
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
  }

  // MARK: Stop, power, removal

  func testStopClosesTheSessionAndTheTransportAnswersNoMore() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("did not stop")
    }
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertGreaterThan(bench.environment.changes, 0)
    guard case .failure(.deviceRemoved) = endpoint.counters() else {
      return XCTFail("still answers")
    }
    guard case .failure(.deviceRemoved) = endpoint.streamWaiting() else {
      return XCTFail("still serves")
    }
    // Stopping again is nothing; a signal after stop touches nothing.
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("second stop failed")
    }
    bench.driver.sessionSignalled()
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
  }

  func testSuspendAndResumeKeepTheTransport() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard case .failure = await bench.driver.resume() else { return XCTFail("resumed while on") }
    guard case .failure = await bench.driver.suspend(target: .on) else {
      return XCTFail("suspended to on")
    }
    guard case .success = await bench.driver.suspend(target: .standby) else {
      return XCTFail("did not suspend")
    }
    let session = try XCTUnwrap(bench.bus.sessions.values.first)
    XCTAssertTrue(bench.run { session.outstanding == 0 })
    XCTAssertTrue(bench.client.send(.command, command(0x0c03)))
    bench.run(turns: 50) { false }
    XCTAssertEqual(bench.bus.adapter.commands, [])
    guard case .success = await bench.driver.resume() else { return XCTFail("did not resume") }
    XCTAssertTrue(bench.run { bench.client.events.count == 1 })
    XCTAssertEqual(bench.bus.adapter.commands, [command(0x0c03)])
    bench.assertClean()
  }

  func testUnpluggingIsToldToTheService() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    let changes = bench.environment.changes
    bench.bus.model.detach(port: 1)
    XCTAssertTrue(
      bench.run {
        if case .failure(.deviceRemoved) = endpoint.counters() { return true }
        return false
      })
    XCTAssertGreaterThan(bench.environment.changes, changes)
    guard case .failure(.deviceRemoved) = await bench.driver.suspend(target: .standby) else {
      return XCTFail("suspended a device that is gone")
    }
    guard case .success = await bench.driver.stop(reason: .removed) else {
      return XCTFail("did not stop")
    }
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertTrue(bench.bus.sessions.isEmpty)
  }

  func testPreparingForRemovalQuietsTheController() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    guard case .success = await bench.driver.prepareForRemoval() else {
      return XCTFail("did not prepare")
    }
    let session = try XCTUnwrap(bench.bus.sessions.values.first)
    XCTAssertTrue(bench.run { session.outstanding == 0 })
    guard case .failure(.deviceRemoved) = endpoint.counters() else {
      return XCTFail("still answers")
    }
    guard case .success = await bench.driver.stop(reason: .removed) else {
      return XCTFail("did not stop")
    }
    XCTAssertEqual(bench.bus.closed, 1)
  }

  func testTheDriverStartsAgainAfterAStop() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("did not stop")
    }
    // A fresh process's memory for the new session.
    let again = try Bench()
    guard case .success = await again.start() else { return XCTFail("did not restart") }
    XCTAssertTrue(again.client.send(.command, command(0x1009)))
    XCTAssertTrue(again.run { again.client.events.count == 1 })
  }
}
