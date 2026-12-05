import PrinterDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver
import UsbPrinter
import UsbPrinterSimulation
import UsbSimulation
import XCTest

/// The class driver as DeviceKit runs it: started through a `DriverContext`
/// on the node the USB core publishes for one of the printer's
/// interfaces, with the manager's, the USB host's and the client's sides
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
    let adapter: SimulatedPrinter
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

    init(_ options: SimulatedPrinter.Options) throws {
      adapter = SimulatedPrinter(options)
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

  /// The driver process around the driver, and the client's end of the stream.
  final class Environment: UsbPrinterEnvironment, @unchecked Sendable {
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

    func sessionMemory(regionBytes count: Int) -> Result<UsbPrinterSessionMemory, DriverError> {
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      regionBytes?.deallocate()
      regionBytes = bytes
      return .success(
        UsbPrinterSessionMemory(ring: UsbRingMapping(usbRing.view), region: UsbTransferRegion(bytes)))
    }
    func stream(backlog: Int) -> Result<UsbPrinterStream, DriverError> {
      if refuseStream { return .failure(.outOfMemory) }
      let ring = RingMemory(count: UInt32(backlog))
      streamRing = ring
      // The client's ends, taken while the ring is fresh.
      client = StreamClient(ring: ring.view)
      return .success(UsbPrinterStream(words: ring.view))
    }
    func awaitSession(milliseconds: UInt32) -> Bool {
      guard !bus.frozen else { return false }
      bus.turn()
      return true
    }
    func signalClient() { clientSignals += 1 }
    func channelChanged() { changes += 1 }
    func released() { releases += 1 }
  }

  /// The manager's side of the bootstrap channel for the interface's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let link: Link?
    var properties = [String: PropertyValue]()
    var registered: (family: String, endpoint: any PrinterChannelEndpoint)?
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
        let endpoint = implementation as? any PrinterChannelEndpoint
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
    let driver: UsbPrinterNodeDriver
    let function: UsbPrinterFunction
    let channel: Int
    var sent: [UInt8] { bus.adapter.sent[channel] }

    init(
      _ options: SimulatedPrinter.Options = .init(), scope: UsbRingScope? = nil,
      interface: Int? = nil, channel: Int = 0
    ) throws {
      let bus = try Bus(options)
      self.bus = bus
      self.channel = channel
      function = try XCTUnwrap(
        UsbPrinterFunction(
          configuration: bus.info.configuration, interface: bus.adapter.interface(of: channel)))
      // The node as the USB core describes it: it reaches its interface.
      let wanted = UInt64(interface ?? Int(function.interface))
      link = Link(bus: bus, scope: scope ?? .interfaces([UInt8(wanted)]))
      let described = try XCTUnwrap(
        bus.info.interfaces.first { $0.properties["usb.interfaceNumber"]?.numeric == wanted })
      environment = Environment(bus: bus)
      manager = Manager(properties: described.properties, link: link)
      driver = UsbPrinterNodeDriver(environment: environment)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var endpoint: (any PrinterChannelEndpoint)? { manager.registered?.endpoint }
    var client: StreamClient { environment.client! }

    /// One turn of every loop, as the signals would run them.
    func turn() {
      bus.turn()
      driver.sessionSignalled()
      _ = endpoint?.streamWaiting()
      environment.client?.read()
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

  // MARK: Matching

  func testProbeAcceptsTheNodesItsManifestMatches() async throws {
    var options = SimulatedPrinter.Options()
    options.scanner = true
    options.legacySetting = true
    let bench = try Bench(options)
    let accepted = await bench.driver.probe(node: bench.manager.info)
    guard case .accept = accepted else { return XCTFail("\(accepted)") }
    XCTAssertTrue(
      UsbPrinterNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(bench.manager.info.properties)
      })
    // The scanner's interface is not a printer's.
    let scanner = try Bench(options, interface: 0)
    let declined = await scanner.driver.probe(node: scanner.manager.info)
    guard case .decline = declined else { return XCTFail("\(declined)") }
    XCTAssertFalse(
      UsbPrinterNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(scanner.manager.info.properties)
      })
    let refused = await scanner.start()
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertEqual(scanner.bus.opened, 0)
  }

  // MARK: Start

  func testStartRegistersTheChannelThePrinterDescribes() async throws {
    var behind = SimulatedPrinter.Options()
    behind.scanner = true
    behind.legacySetting = true
    for options in [SimulatedPrinter.Options(), behind] {
      for channel in 0..<options.channels {
        let bench = try Bench(options, channel: channel)
        let result = await bench.start()
        guard case .success = result else { return XCTFail("\(result)") }
        let endpoint = try XCTUnwrap(bench.endpoint)
        XCTAssertEqual(bench.manager.registered?.family, PrinterFamily.familyName)
        XCTAssertEqual(endpoint.description.channel, bench.function.interface)
        XCTAssertEqual(
          endpoint.description.identity,
          PrinterIdentity(deviceID: Array(options.deviceID.utf8)))
        let state = try endpoint.state().get()
        XCTAssertNil(state.status)
        XCTAssertEqual(state.counters, PrinterChannelCounters())
        XCTAssertEqual(bench.bus.opened, 1)
        bench.assertClean()
      }
    }
  }

  func testRemoteWakeCapabilityIsPublished() async throws {
    var options = SimulatedPrinter.Options()
    options.remoteWake = true
    let wake = try Bench(options)
    guard case .success = await wake.start() else { return XCTFail("did not start") }
    XCTAssertEqual(wake.manager.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(UsbPrinterNodeDriver.manifestEntry.power.wakeEvents, ["printer"])

    let plain = try Bench()
    guard case .success = await plain.start() else { return XCTFail("did not start") }
    XCTAssertNil(plain.manager.properties["power.wakeCapable"])
  }

  func testBytesStatusAndAbortGoThroughTheRegisteredChannel() async throws {
    var options = SimulatedPrinter.Options()
    options.scanner = true
    let bench = try Bench(options, channel: 1)
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    let outgoing = pattern(20_000, seed: 21)
    let incoming = pattern(15_000, seed: 22)
    bench.bus.adapter.respond(incoming, channel: 1)
    var next = 0
    XCTAssertTrue(
      bench.run(turns: 10_000) {
        next += bench.client.send(Array(outgoing[next...]))
        return bench.sent.count == outgoing.count && bench.client.received.count == incoming.count
      })
    XCTAssertEqual(bench.sent, outgoing)
    XCTAssertEqual(bench.client.received, incoming)

    bench.bus.adapter.portStatus = 0b0011_1000
    guard case .success = endpoint.requestStatus() else { return XCTFail("status refused") }
    XCTAssertTrue(bench.run { bench.client.statuses.count == 1 })
    XCTAssertEqual(try endpoint.state().get().status, [.paperEmpty, .selected])

    bench.bus.adapter.holdsOutput = [1]
    bench.client.send(pattern(900, seed: 23))
    bench.run(turns: 20) { false }
    guard case .success = endpoint.abort() else { return XCTFail("abort refused") }
    XCTAssertTrue(bench.run { bench.client.restarts == 1 })
    bench.bus.adapter.holdsOutput = []
    bench.run(turns: 50) { false }
    XCTAssertEqual(bench.sent, outgoing)
    let state = try endpoint.state().get()
    XCTAssertEqual(state.counters.aborts, 1)
    XCTAssertEqual(state.counters.bytesReceived, UInt64(incoming.count))
    XCTAssertEqual(bench.bus.adapter.softResets, [0, 1])
    // Both peers were woken, not polled.
    XCTAssertGreaterThan(bench.bus.signals, 0)
    XCTAssertGreaterThan(bench.environment.clientSignals, 0)
    XCTAssertTrue(bench.driver.diagnostics(topic: "").contains("running"))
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
    // A node that does not reach its interface.
    do {
      let bench = try Bench(scope: .interfaces([1]))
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

  func testStopClosesTheSessionAndTheChannelAnswersNoMore() async throws {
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
    guard case .failure(.deviceRemoved) = endpoint.abort() else { return XCTFail("still aborts") }
    guard case .failure(.deviceRemoved) = endpoint.requestStatus() else {
      return XCTFail("still asks")
    }
    // Stopping again is nothing; a signal after stop touches nothing.
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("second stop failed")
    }
    bench.driver.sessionSignalled()
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
  }

  func testSuspendAndResumeKeepTheChannel() async throws {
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
    // The printer is not reached while it sleeps.
    let endpoint = try XCTUnwrap(bench.endpoint)
    guard case .failure = endpoint.abort() else { return XCTFail("aborted while suspended") }
    guard case .failure = endpoint.requestStatus() else { return XCTFail("asked while suspended") }
    bench.run(turns: 50) { false }
    XCTAssertEqual(bench.sent, [])
    XCTAssertEqual(session.outstanding, 0)
    guard case .success = await bench.driver.resume() else { return XCTFail("did not resume") }
    XCTAssertTrue(bench.run { bench.sent == [1, 2, 3] })
    XCTAssertEqual(bench.client.restarts, 0)
    bench.assertClean()
  }

  func testUnpluggingIsToldToTheChannelsClient() async throws {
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
    XCTAssertTrue(again.run { again.sent == [4, 2] })
  }
}
