import SerialPort
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver
import UsbSerial
import UsbSerialSimulation
import UsbSimulation
import XCTest

/// The class driver as DeviceKit runs it: started through a `DriverContext`
/// on the node the USB core publishes for the adapter's communication
/// interface, with the manager's, the USB host's and the client's sides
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
    let device: SimulatedUsbDevice
    var adapter: SimulatedSerialAdapter { device as! SimulatedSerialAdapter }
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

    convenience init(_ options: SimulatedSerialAdapter.Options) throws {
      try self.init(device: SimulatedSerialAdapter(options))
    }
    init(device: SimulatedUsbDevice) throws {
      self.device = device
      model.attach(device, port: 1)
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
        for event in serviced.events {
          if case .wokeUp(let slot) = event { host.wokeUp(slot: slot) }
        }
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
  /// streams. Every grant is kept: a multi-port chip takes one session and
  /// one stream per port.
  final class Environment: UsbSerialEnvironment, @unchecked Sendable {
    let bus: Bus
    var usbRings: [RingMemory] = []
    var streamRings: [RingMemory] = []
    var clients: [StreamClient] = []
    var regions: [UnsafeMutableRawBufferPointer] = []
    var clientSignals = 0
    var changes = 0
    var releases = 0
    var deadlines: [UInt32] = []
    var refuseStream = false

    init(bus: Bus) { self.bus = bus }
    deinit { for region in regions { region.deallocate() } }

    /// The first port's client, for the single-port cases.
    var client: StreamClient? { clients.first }

    func sessionMemory(regionBytes count: Int) -> Result<UsbSerialSessionMemory, DriverError> {
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      regions.append(bytes)
      let ring = RingMemory()
      usbRings.append(ring)
      return .success(
        UsbSerialSessionMemory(ring: UsbRingMapping(ring.view), region: UsbTransferRegion(bytes)))
    }
    func stream(backlog: Int) -> Result<UsbSerialStream, DriverError> {
      if refuseStream { return .failure(.outOfMemory) }
      let ring = RingMemory(count: UInt32(backlog))
      streamRings.append(ring)
      // The client's ends, taken while the ring is fresh.
      clients.append(StreamClient(ring: ring.view))
      return .success(UsbSerialStream(words: ring.view))
    }
    func awaitSession(milliseconds: UInt32) -> Bool {
      guard !bus.frozen else { return false }
      bus.turn()
      return true
    }
    func setDeadline(milliseconds: UInt32) { deadlines.append(milliseconds) }
    func signalClient() { clientSignals += 1 }
    func portChanged() { changes += 1 }
    func released() { releases += 1 }
  }

  /// The manager's side of the bootstrap channel for the interface's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let link: Link?
    var properties = [String: PropertyValue]()
    var registered: (family: String, endpoint: any SerialPortEndpoint)?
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
    var children: [(handle: NodeHandle, input: NodeDescriptionInput)] = []
    var unpublished: [NodeHandle] = []
    var registrations: [(family: String, node: UInt64, endpoint: any SerialPortEndpoint)] = []

    func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
      let handle = NodeHandle(rawValue: 100 + UInt64(children.count))!
      children.append((handle, child))
      return .success(handle)
    }
    func unpublish(child: NodeHandle) {
      unpublished.append(child)
      children.removeAll { $0.handle == child }
    }
    func setProperty(key: String, value: PropertyValue) { properties[key] = value }
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      let owns = node.rawValue == info.id || children.contains { $0.handle == node }
      guard !refuseRegistration, owns,
        let endpoint = implementation as? any SerialPortEndpoint
      else { return .failure(.invalidRequest("not registered")) }
      registered = (family, endpoint)
      registrations.append((family, node.rawValue, endpoint))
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
    let driver: UsbSerialNodeDriver
    let function: UsbSerialFunction

    init(
      _ options: SimulatedSerialAdapter.Options = .init(), scope: UsbRingScope? = nil,
      interface: Int? = nil
    ) throws {
      bus = try Bus(options)
      function = try XCTUnwrap(
        UsbSerialFunction.functions(
          configuration: bus.info.configuration, bytes: bus.info.configurationBytes
        ).first)
      link = Link(bus: bus, scope: scope ?? .interfaces(function.interfaces))
      // The node as the USB core describes it.
      let wanted = UInt64(interface ?? Int(function.controlInterface))
      let described = try XCTUnwrap(
        bus.info.interfaces.first { $0.properties["usb.interfaceNumber"]?.numeric == wanted })
      environment = Environment(bus: bus)
      manager = Manager(properties: described.properties, link: link)
      driver = UsbSerialNodeDriver(environment: environment)
    }

    /// A bridge chip, and the driver on its device's node or on the node
    /// of one of its interfaces.
    init(chip: SimulatedSerialBridge, interface: UInt8? = nil, scope: UsbRingScope? = nil) throws {
      bus = try Bus(device: chip)
      let bridge = try XCTUnwrap(
        UsbSerialBridge.known(
          vendor: bus.info.descriptor.vendor, product: bus.info.descriptor.product))
      function = try XCTUnwrap(
        UsbSerialFunction(
          bridge: bridge, device: bus.info.descriptor, configuration: bus.info.configuration,
          interface: interface ?? 0))
      let properties: [String: PropertyValue]
      if let interface {
        properties = try XCTUnwrap(
          bus.info.interfaces.first {
            $0.properties["usb.interfaceNumber"]?.numeric == UInt64(interface)
          }
        ).properties
        link = Link(bus: bus, scope: scope ?? .interfaces([interface]))
      } else {
        properties = usbDeviceProperties(device: bus.info.descriptor, speed: bus.info.speed)
        link = Link(bus: bus, scope: scope ?? .device)
      }
      environment = Environment(bus: bus)
      manager = Manager(properties: properties, link: link)
      driver = UsbSerialNodeDriver(environment: environment)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var endpoint: (any SerialPortEndpoint)? { manager.registered?.endpoint }
    var client: StreamClient { environment.client! }

    /// One turn of every loop, as the signals would run them.
    func turn() {
      bus.turn()
      driver.sessionSignalled()
      for registration in manager.registrations { _ = registration.endpoint.streamWaiting() }
      for client in environment.clients { client.read() }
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
      XCTAssertEqual(bus.device.protocolErrors, [], file: file, line: line)
    }
  }

  // MARK: Matching

  func testProbeAcceptsTheNodesItsManifestMatches() async throws {
    let bench = try Bench()
    let accepted = await bench.driver.probe(node: bench.manager.info)
    guard case .accept = accepted else { return XCTFail("\(accepted)") }
    XCTAssertTrue(
      UsbSerialNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(bench.manager.info.properties)
      })
    // The data interface's node is not the function's.
    let data = try Bench(interface: Int(bench.function.dataInterface))
    let declined = await data.driver.probe(node: data.manager.info)
    guard case .decline = declined else { return XCTFail("\(declined)") }
    let refused = await data.start()
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertEqual(data.bus.opened, 0)
  }

  // MARK: Start

  func testStartRegistersThePortTheDeviceDescribes() async throws {
    var plain = SimulatedSerialAdapter.Options()
    plain.capabilities = 0b0010
    plain.notifies = false
    for options in [SimulatedSerialAdapter.Options(), plain] {
      let bench = try Bench(options)
      let result = await bench.start()
      guard case .success = result else { return XCTFail("\(result)") }
      let endpoint = try XCTUnwrap(bench.endpoint)
      XCTAssertEqual(bench.manager.registered?.family, SerialFamily.familyName)
      XCTAssertEqual(endpoint.description.sendsBreak, options.capabilities & 0b100 != 0)
      XCTAssertEqual(endpoint.description.reportsSignals, options.notifies)
      let state = try endpoint.state().get()
      XCTAssertEqual(state.lineCoding?.bitsPerSecond, 9600)
      XCTAssertEqual(state.controlLines, [])
      XCTAssertEqual(bench.bus.opened, 1)
      bench.assertClean()
    }
  }

  func testBytesAndLineStateFlowThroughTheRegisteredPort() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    let outgoing = pattern(20_000, seed: 21)
    let incoming = pattern(15_000, seed: 22)
    bench.bus.adapter.receive(incoming)
    var next = 0
    XCTAssertTrue(
      bench.run(turns: 10_000) {
        next += bench.client.send(Array(outgoing[next...]))
        return bench.bus.adapter.sent.count == outgoing.count
          && bench.client.received.count == incoming.count
      })
    XCTAssertEqual(bench.bus.adapter.sent, outgoing)
    XCTAssertEqual(bench.client.received, incoming)

    let coding = SerialLineCoding(bitsPerSecond: 57600, dataBits: 7, parity: .even, stopBits: .one)
    bench.client.request(.setLineCoding(coding, tag: 1))
    bench.client.request(.setControlLines(.dataTerminalReady, tag: 2))
    bench.bus.adapter.serialState(1)
    XCTAssertTrue(bench.run { bench.client.replies.count == 2 && !bench.client.signals.isEmpty })
    let state = try endpoint.state().get()
    XCTAssertEqual(state.lineCoding, coding)
    XCTAssertEqual(state.controlLines, .dataTerminalReady)
    XCTAssertEqual(state.signals, .carrierDetect)
    XCTAssertEqual(state.counters.bytesSent, UInt64(outgoing.count))
    XCTAssertEqual(state.counters.bytesReceived, UInt64(incoming.count))
    // Both peers were woken, not polled.
    XCTAssertGreaterThan(bench.bus.signals, 0)
    XCTAssertGreaterThan(bench.environment.clientSignals, 0)
    bench.assertClean()
  }

  /// A CP210x has no signal endpoint, so the node driver carries the
  /// function's deadline to its environment and the answer back to the
  /// registered port.
  func testCP210xDeadlinePollsThroughTheNodeDriver() async throws {
    let chip = SimulatedCP210x()
    let bench = try Bench(chip: chip, interface: 0)
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    XCTAssertTrue(endpoint.description.reportsSignals)
    XCTAssertEqual(bench.environment.deadlines, [100])

    chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true))
    for _ in 0..<50 { bench.turn() }
    XCTAssertEqual(bench.client.signals, [])
    bench.driver.deadlinePassed()
    XCTAssertTrue(bench.run { !bench.client.signals.isEmpty })
    XCTAssertEqual(bench.client.signals.last, [.dataSetReady, .carrierDetect, .ringIndicator])
    let state = try endpoint.state().get()
    XCTAssertEqual(state.signals, [.dataSetReady, .carrierDetect])
    XCTAssertEqual(bench.environment.deadlines.last, 100)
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
    // A node that does not reach the data interface.
    do {
      let bench = try Bench(scope: .interfaces([0]))
      guard case .failure(.unsupported) = await bench.start() else { return XCTFail("started") }
      XCTAssertEqual(bench.bus.opened, 0)
    }
    // No stream, no session, no registration: each gives back what was taken.
    for failure in 0..<4 {
      let bench = try Bench()
      switch failure {
      case 0: bench.environment.refuseStream = true
      case 1: bench.link.refuse = true
      case 2: bench.manager.refuseRegistration = true
      default: bench.bus.frozen = true
      }
      let result = await bench.start()
      guard case .failure(let error) = result else { return XCTFail("case \(failure) started") }
      if failure == 3 { XCTAssertEqual(error, .deviceNotResponding) }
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

  func testStopClosesTheSessionAndThePortAnswersNoMore() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("did not stop")
    }
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertGreaterThan(bench.environment.changes, 0)
    guard case .failure(.deviceRemoved) = endpoint.state() else { return XCTFail("still answers") }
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

  func testRemoteWakeCapabilityIsPublished() async throws {
    var options = SimulatedSerialAdapter.Options()
    options.remoteWake = true
    let wake = try Bench(options)
    guard case .success = await wake.start() else { return XCTFail("did not start") }
    XCTAssertEqual(wake.manager.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(UsbSerialNodeDriver.manifestEntry.power.wakeEvents, ["serial"])

    let plain = try Bench()
    guard case .success = await plain.start() else { return XCTFail("did not start") }
    XCTAssertNil(plain.manager.properties["power.wakeCapable"])
  }

  func testSuspendAndResumeKeepThePort() async throws {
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
    bench.client.send([1, 2, 3])
    bench.run(turns: 50) { false }
    XCTAssertEqual(bench.bus.adapter.sent, [])
    guard case .success = await bench.driver.resume() else { return XCTFail("did not resume") }
    XCTAssertTrue(bench.run { bench.bus.adapter.sent == [1, 2, 3] })
    bench.assertClean()
  }

  func testUnpluggingIsToldToThePortsClient() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    let changes = bench.environment.changes
    bench.bus.model.detach(port: 1)
    XCTAssertTrue(
      bench.run {
        if case .failure(.deviceRemoved) = endpoint.state() { return true }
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

  func testPreparingForRemovalQuietsTheFunction() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    guard case .success = await bench.driver.prepareForRemoval() else {
      return XCTFail("did not prepare")
    }
    let session = try XCTUnwrap(bench.bus.sessions.values.first)
    XCTAssertTrue(bench.run { session.outstanding == 0 })
    guard case .failure(.deviceRemoved) = endpoint.state() else { return XCTFail("still answers") }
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
    again.client.send([4, 2])
    XCTAssertTrue(again.run { again.bus.adapter.sent == [4, 2] })
  }

  // MARK: Multi-port chips

  func testAMultiPortChipServesEveryPortOnItsOwnNode() async throws {
    let bench = try Bench(chip: SimulatedFTDIMulti(ports: 2, highSpeed: true))
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    // Two children, each with the port's interface number, each with a
    // Serial endpoint.
    XCTAssertEqual(bench.manager.children.count, 2)
    XCTAssertEqual(bench.manager.registrations.count, 2)
    XCTAssertEqual(bench.bus.opened, 2)
    let byInterface = bench.manager.children.map {
      ($0.input.properties["usb.interfaceNumber"]?.numeric, $0.handle, $0.input)
    }
    XCTAssertEqual(byInterface.compactMap { $0.0 }.sorted(), [0, 1])
    for registration in bench.manager.registrations {
      XCTAssertEqual(registration.family, SerialFamily.familyName)
      XCTAssertTrue(registration.node != bench.manager.info.id)
    }
    let chip = try XCTUnwrap(bench.bus.device as? SimulatedFTDIMulti)
    XCTAssertTrue(chip.ports[0].line.bitsPerSecond != 0)
    XCTAssertTrue(chip.ports[1].line.bitsPerSecond != 0)

    // Bytes on the second port travel its own stream and no other.
    let clientB = try XCTUnwrap(bench.environment.clients.dropFirst().first)
    let outgoing = pattern(1200, seed: 31)
    let incoming = pattern(900, seed: 32)
    chip.receive(incoming, port: 1)
    var sent = 0
    XCTAssertTrue(
      bench.run(turns: 10_000) {
        sent += clientB.send(Array(outgoing[sent...]))
        return chip.ports[1].sent.count == outgoing.count && clientB.received.count == incoming.count
      })
    XCTAssertEqual(chip.ports[1].sent, outgoing)
    XCTAssertEqual(clientB.received, incoming)
    XCTAssertEqual(chip.ports[0].sent, [])

    // The first port's stream answers its own client.
    let clientA = try XCTUnwrap(bench.environment.clients.first)
    clientA.send([7, 7, 7])
    chip.receive([8], port: 0)
    XCTAssertTrue(bench.run { chip.ports[0].sent == [7, 7, 7] && clientA.received == [8] })

    // A line coding on one port leaves the other where it was.
    let before = chip.ports[0].line.bitsPerSecond
    clientB.request(
      .setLineCoding(
        SerialLineCoding(bitsPerSecond: 38_400, dataBits: 8, parity: .none, stopBits: .one),
        tag: 5))
    XCTAssertTrue(bench.run { clientB.replies[5] != nil })
    XCTAssertEqual(clientB.replies[5], .done)
    XCTAssertEqual(chip.ports[1].line.bitsPerSecond, 38_400)
    XCTAssertEqual(chip.ports[0].line.bitsPerSecond, before)
    bench.assertClean()
  }

  func testAFourPortChipBringsUpEveryPort() async throws {
    let bench = try Bench(chip: SimulatedFTDIMulti(ports: 4, highSpeed: true))
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    XCTAssertEqual(bench.manager.children.count, 4)
    XCTAssertEqual(bench.manager.registrations.count, 4)
    XCTAssertEqual(bench.bus.opened, 4)
    XCTAssertEqual(
      bench.manager.children.compactMap { $0.input.properties["usb.interfaceNumber"]?.numeric }
        .sorted(),
      [0, 1, 2, 3])
    let chip = try XCTUnwrap(bench.bus.device as? SimulatedFTDIMulti)
    for port in chip.ports {
      XCTAssertTrue(port.line.bitsPerSecond != 0)
    }
    // The ports answer state independently.
    for (index, registration) in bench.manager.registrations.enumerated() {
      let state = try registration.endpoint.state().get()
      XCTAssertEqual(state.lineCoding?.bitsPerSecond, 9600, "port \(index)")
    }
    bench.assertClean()
  }

  func testAMultiPortChipStopsAsOneDevice() async throws {
    let bench = try Bench(chip: SimulatedFTDIMulti(ports: 2, highSpeed: true))
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("did not stop")
    }
    XCTAssertEqual(bench.bus.opened, bench.bus.closed)
    XCTAssertTrue(bench.bus.sessions.isEmpty)
    XCTAssertEqual(bench.environment.releases, 1)
    // The ports' nodes are gone and their endpoints answer no more.
    XCTAssertEqual(bench.manager.children.count, 0)
    XCTAssertEqual(bench.manager.unpublished.count, 2)
    for registration in bench.manager.registrations {
      guard case .failure(.deviceRemoved) = registration.endpoint.state() else {
        return XCTFail("a port still answers")
      }
    }
  }

  /// A PL256x chip is one device whose ports come up together: each port
  /// gets its own session, child node and UART reset, and bytes on one do
  /// not enter another's stream.
  func testAPL256XServesEveryPortOnItsOwnNode() async throws {
    let bench = try Bench(chip: SimulatedPL256X(ports: 2))
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    XCTAssertEqual(bench.manager.children.count, 2)
    XCTAssertEqual(bench.manager.registrations.count, 2)
    XCTAssertEqual(bench.bus.opened, 2)
    XCTAssertEqual(
      bench.manager.children.compactMap { $0.input.properties["usb.interfaceNumber"]?.numeric }
        .sorted(),
      [0, 1])
    let chip = try XCTUnwrap(bench.bus.device as? SimulatedPL256X)
    XCTAssertEqual(chip.ports.map(\.resets), [1, 1])
    XCTAssertTrue(chip.ports.allSatisfy { $0.line.bitsPerSecond == 9600 })

    let clientB = try XCTUnwrap(bench.environment.clients.dropFirst().first)
    let outgoing = pattern(900, seed: 33)
    let incoming = pattern(700, seed: 34)
    chip.receive(incoming, port: 1)
    var sent = 0
    XCTAssertTrue(
      bench.run(turns: 8000) {
        sent += clientB.send(Array(outgoing[sent...]))
        return chip.ports[1].sent.count == outgoing.count && clientB.received.count == incoming.count
      })
    XCTAssertEqual(chip.ports[1].sent, outgoing)
    XCTAssertEqual(clientB.received, incoming)
    XCTAssertEqual(chip.ports[0].sent, [])

    clientB.request(
      .setLineCoding(
        SerialLineCoding(bitsPerSecond: 24_000_000, dataBits: 8, parity: .none, stopBits: .one),
        tag: 6))
    XCTAssertTrue(bench.run { clientB.replies[6] != nil })
    XCTAssertEqual(clientB.replies[6], .done)
    XCTAssertEqual(chip.ports[1].line.bitsPerSecond, 24_000_000)
    XCTAssertEqual(chip.ports[0].line.bitsPerSecond, 9600)
    bench.assertClean()
  }

  /// Two ports' timed work is certified apart: the chip has the one
  /// environment deadline, so a fire answers the one wait it was asked
  /// for and never certifies toward another port's. Two equal holds
  /// begun together end one fire at a time, in the order they were
  /// asked, the second never early for the first's fire.
  func testMultiPortBreaksAreTimedApart() async throws {
    let bench = try Bench(chip: SimulatedFTDIMulti(ports: 2, highSpeed: true))
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let chip = try XCTUnwrap(bench.bus.device as? SimulatedFTDIMulti)
    let clientA = try XCTUnwrap(bench.environment.clients.first)
    let clientB = try XCTUnwrap(bench.environment.clients.dropFirst().first)

    clientA.request(.sendBreak(milliseconds: 250, tag: 100))
    XCTAssertTrue(bench.run { clientA.replies[100] != nil })
    XCTAssertEqual(clientA.replies[100], .done)
    XCTAssertTrue(chip.ports[0].line.breaking)
    clientB.request(.sendBreak(milliseconds: 250, tag: 100))
    XCTAssertTrue(bench.run { clientB.replies[100] != nil })
    XCTAssertEqual(clientB.replies[100], .done)
    XCTAssertTrue(chip.ports[1].line.breaking)

    // One fire is one wait's: the first hold asked first ends, the
    // second is held until a fire of its own.
    bench.driver.deadlinePassed()
    XCTAssertTrue(bench.run { !chip.ports[0].line.breaking })
    XCTAssertTrue(chip.ports[1].line.breaking)
    bench.driver.deadlinePassed()
    XCTAssertTrue(bench.run { !chip.ports[1].line.breaking })
    bench.assertClean()
  }

  func testAMultiPortChipsInterfaceNodesAreNotTheDrivers() async throws {
    let bench = try Bench(chip: SimulatedFTDIMulti(ports: 2, highSpeed: true), interface: 1)
    let probed = await bench.driver.probe(node: bench.manager.info)
    guard case .decline = probed else { return XCTFail("\(probed)") }
    guard case .failure = await bench.start() else {
      return XCTFail("an interface node started the multi-port chip's driver")
    }
    XCTAssertEqual(bench.bus.opened, 0)
  }

  func testAMultiPortChipSuspendsAndResumesAsOneDevice() async throws {
    let bench = try Bench(chip: SimulatedFTDIMulti(ports: 2, highSpeed: true))
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    guard case .success = await bench.driver.suspend(target: .standby) else {
      return XCTFail("did not suspend")
    }
    for session in bench.bus.sessions.values {
      XCTAssertTrue(bench.run { session.outstanding == 0 })
    }
    let chip = try XCTUnwrap(bench.bus.device as? SimulatedFTDIMulti)
    let clientA = try XCTUnwrap(bench.environment.clients.first)
    let clientB = try XCTUnwrap(bench.environment.clients.dropFirst().first)
    clientA.send([1])
    clientB.send([2])
    bench.run(turns: 50) { false }
    XCTAssertEqual(chip.ports[0].sent, [])
    XCTAssertEqual(chip.ports[1].sent, [])
    guard case .success = await bench.driver.resume() else { return XCTFail("did not resume") }
    XCTAssertTrue(bench.run { chip.ports[0].sent == [1] && chip.ports[1].sent == [2] })
    bench.assertClean()
  }

}

