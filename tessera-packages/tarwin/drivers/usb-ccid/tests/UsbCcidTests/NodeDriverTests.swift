import SmartCardDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbCcid
import UsbCcidSimulation
import UsbHost
import UsbHostDriver
import UsbSimulation
import XCTest

/// The class driver as DeviceKit runs it: started through a `DriverContext`
/// on the node the USB core publishes for the CCID interface, with the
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
  final class Environment: UsbCcidEnvironment, @unchecked Sendable {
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

    func sessionMemory(regionBytes count: Int) -> Result<UsbCcidSessionMemory, DriverError> {
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      region?.deallocate()
      region = bytes
      return .success(
        UsbCcidSessionMemory(ring: UsbRingMapping(ring.view), region: UsbTransferRegion(bytes)))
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
    func slotsChanged() { changes += 1 }
    func released() { releases += 1 }
  }

  /// The manager's side of the bootstrap channel for the interface's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let link: Link?
    var registered: (family: String, endpoint: any SmartCardReaderEndpoint)?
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
        let endpoint = implementation as? any SmartCardReaderEndpoint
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

  /// One driver on the reader that is on the bus now.
  final class Bench {
    let reader: SimulatedCardReader
    let bus: SimulatedBus
    let link: Link
    let environment: Environment
    let manager: Manager
    let driver: UsbCcidNodeDriver
    private var stopped = false

    init(
      _ options: SimulatedCardReader.Options = .init(), cards: [SimulatedSmartCard?] = [],
      configuration: UsbCcidConfiguration = .init(), interface: UInt8? = nil,
      scope: UsbRingScope? = nil
    ) throws {
      let reader = SimulatedCardReader(options)
      for (slot, card) in cards.enumerated() { if let card { reader.insert(card, slot: slot) } }
      self.reader = reader
      bus = try SimulatedBus { $0.attach(reader, port: 1) }
      let info = try XCTUnwrap(bus.device(port: 1))
      let number = interface ?? reader.interface
      link = Link(bus: bus, device: info, scope: scope ?? .interfaces([number]))
      let described = try XCTUnwrap(
        info.interfaces.first { $0.properties["usb.interfaceNumber"]?.numeric == UInt64(number) })
      environment = Environment(bus: bus)
      environment.link = link
      manager = Manager(properties: described.properties, link: link)
      driver = UsbCcidNodeDriver(environment: environment, configuration: configuration)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var endpoint: (any SmartCardReaderEndpoint)? { manager.registered?.endpoint }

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

    func state(_ slot: UInt8 = 0) -> SmartCardSlotState? { try? endpoint?.state(slot: slot).get() }

    @discardableResult func finish(_ slot: UInt8 = 0) async throws -> SmartCardSlotState {
      try await run { self.state(slot)?.activity == .idle || self.state(slot) == nil }
      return try XCTUnwrap(state(slot))
    }

    func exchange(_ apdu: [UInt8], slot: UInt8 = 0) async throws -> [UInt8]? {
      let endpoint = try XCTUnwrap(endpoint)
      try endpoint.transmit(slot: slot, apdu: apdu).get()
      try await finish(slot)
      return try endpoint.takeResponse(slot: slot).get()
    }

    func assertClean(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertEqual(bus.model.findings, [], file: file, line: line)
      XCTAssertEqual(reader.protocolErrors, [], file: file, line: line)
    }
  }

  private func reader(_ change: (inout SimulatedCardReader.Options) -> Void = { _ in })
    -> SimulatedCardReader.Options
  {
    var options = SimulatedCardReader.Options()
    change(&options)
    return options
  }

  // MARK: Matching

  func testProbeAcceptsTheNodesItsManifestMatches() async throws {
    let bench = try Bench(reader { $0.keyboard = true })
    let accepted = await bench.driver.probe(node: bench.manager.info)
    guard case .accept = accepted else { return XCTFail("\(accepted)") }
    XCTAssertTrue(
      UsbCcidNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(bench.manager.info.properties)
      })
    XCTAssertEqual(UsbCcidNodeDriver.manifestEntry.familiesOffered, [SmartCardFamily.familyName])
    // The keyboard beside it is not for this driver.
    let other = try Bench(reader { $0.keyboard = true }, interface: 0)
    let declined = await other.driver.probe(node: other.manager.info)
    guard case .decline = declined else { return XCTFail("\(declined)") }
    XCTAssertFalse(
      UsbCcidNodeDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(other.manager.info.properties)
      })
    let refused = await other.start()
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertNil(other.link.opened)
  }

  // MARK: Start

  func testStartRegistersTheReader() async throws {
    let inserted = SimulatedSmartCard()
    let bench = try Bench(reader { $0.slots = 2 }, cards: [inserted, nil])
    try await bench.start().get()
    XCTAssertEqual(bench.manager.registered?.family, SmartCardFamily.familyName)
    let endpoint = try XCTUnwrap(bench.endpoint)
    XCTAssertEqual(endpoint.description.slots, 2)
    XCTAssertEqual(endpoint.description.vendor, UInt32(bench.reader.vendor))
    XCTAssertEqual(endpoint.description.product, UInt32(bench.reader.product))
    XCTAssertTrue(endpoint.description.extendedLengths)
    XCTAssertEqual(bench.state(0)?.presence, .present)
    XCTAssertEqual(bench.state(1)?.presence, .empty)

    try endpoint.powerOn(slot: 0).get()
    let state = try await bench.finish()
    XCTAssertEqual(state.presence, .powered(atr: inserted.answerToReset, protocol: .t1))
    XCTAssertGreaterThan(bench.environment.changes, 0)
    let data = pattern(600, seed: 9)
    let response = try await bench.exchange(extendedCommand(0xa0, data: data, expects: 0))
    XCTAssertEqual(response, data + [0x90, 0x00])
    XCTAssertTrue(bench.driver.diagnostics(topic: "").contains("running"))
    bench.assertClean()
    XCTAssertEqual(inserted.protocolErrors, [])
  }

  func testAReaderOfShortApdusSaysSo() async throws {
    let bench = try Bench(reader { $0.level = .shortAPDU }, cards: [SimulatedSmartCard()])
    try await bench.start().get()
    XCTAssertEqual(bench.endpoint?.description.extendedLengths, false)
  }


  func testAPinEntryThroughTheEndpoint() async throws {
    var received: [UInt8]?
    let inserted = SimulatedSmartCard()
    inserted.application = { _, data, _ in
      received = data
      return SimulatedCardAnswer(status: 0x9000)
    }
    let bench = try Bench(reader {
      $0.level = .shortAPDU
      $0.pinVerification = true
    }, cards: [inserted])
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.endpoint)
    XCTAssertTrue(endpoint.description.pinVerification)
    XCTAssertFalse(endpoint.description.pinModification)
    try endpoint.powerOn(slot: 0).get()
    try await bench.finish()
    bench.reader.pinEntries = ["1357"]
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting.format = .ascii
    verification.formatting.blockBytes = 8
    try endpoint.enterPIN(slot: 0, operation: .verify(verification)).get()
    try await bench.finish()
    XCTAssertEqual(received, [0x31, 0x33, 0x35, 0x37, 0xff, 0xff, 0xff, 0xff])
    XCTAssertEqual(try endpoint.takeResponse(slot: 0).get(), [0x90, 0x00])
    bench.assertClean()
    XCTAssertEqual(inserted.protocolErrors, [])
  }

  func testStartIsRefusedWhereTheReaderCannotBeDriven() async throws {
    // A reader of single characters.
    var bench = try Bench(reader { $0.level = .character })
    var refused = await bench.start()
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertNil(bench.link.opened)
    XCTAssertNil(bench.manager.registered)

    // A node that does not reach the interface.
    bench = try Bench(reader { $0.keyboard = true }, scope: .interfaces([0]))
    refused = await bench.start()
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertNil(bench.link.opened)

    // A manager that refuses the endpoint: the session is given back.
    bench = try Bench()
    bench.manager.refuseRegistration = true
    refused = await bench.start()
    guard case .failure = refused else { return XCTFail("\(refused)") }
    XCTAssertEqual(bench.link.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertTrue(bench.bus.sessions.isEmpty)
  }

  func testAReaderThatNeverAnswersIsGivenUpAtStart() async throws {
    var configuration = UsbCcidConfiguration()
    configuration.responseMilliseconds = 200
    let bench = try Bench(configuration: configuration)
    bench.reader.mute = true
    let refused = await bench.start()
    guard case .failure(.deviceNotResponding) = refused else { return XCTFail("\(refused)") }
    XCTAssertNil(bench.manager.registered)
    XCTAssertEqual(bench.link.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
  }

  func testStartedTwiceIsRefused() async throws {
    let bench = try Bench()
    try await bench.start().get()
    let again = await bench.start()
    guard case .failure(.invalidRequest) = again else { return XCTFail("\(again)") }
  }

  // MARK: Running

  func testACardThatArrivesIsToldToTheClient() async throws {
    let bench = try Bench()
    try await bench.start().get()
    XCTAssertEqual(bench.state()?.presence, .empty)
    let changes = bench.environment.changes
    bench.reader.insert(SimulatedSmartCard())
    try await bench.run { bench.state()?.presence == .present }
    XCTAssertEqual(bench.state()?.presence, .present)
    XCTAssertGreaterThan(bench.environment.changes, changes)
    bench.assertClean()
  }

  func testAReaderWithoutAnInterruptEndpointIsPolledThroughTheDeadline() async throws {
    var configuration = UsbCcidConfiguration()
    configuration.pollMilliseconds = 20
    let bench = try Bench(reader { $0.hasInterrupt = false }, configuration: configuration)
    try await bench.start().get()
    XCTAssertNotNil(bench.environment.deadline)
    bench.reader.insert(SimulatedSmartCard())
    try await bench.run { bench.state()?.presence == .present }
    XCTAssertEqual(bench.state()?.presence, .present)
    bench.assertClean()
  }

  func testTheCommandThatGetsNoAnswerEndsThroughTheDeadline() async throws {
    var configuration = UsbCcidConfiguration()
    configuration.responseMilliseconds = 30
    let bench = try Bench(cards: [SimulatedSmartCard()], configuration: configuration)
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.endpoint)
    try endpoint.powerOn(slot: 0).get()
    try await bench.finish()
    bench.reader.holdsAnswers = true
    let response = try await bench.exchange(command(0xd0))
    XCTAssertNil(response)
    XCTAssertEqual(bench.state()?.failure, .transport)
  }

  // MARK: Power and removal

  func testSuspendAndResume() async throws {
    let inserted = SimulatedSmartCard()
    let bench = try Bench(cards: [inserted])
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.endpoint)
    try endpoint.powerOn(slot: 0).get()
    try await bench.finish()

    let on = await bench.driver.suspend(target: .on)
    guard case .failure(.invalidRequest) = on else { return XCTFail("\(on)") }
    // Not while a card is spoken to.
    bench.reader.hold()
    try endpoint.transmit(slot: 0, apdu: command(0xd0)).get()
    let busy = await bench.driver.suspend(target: .standby)
    guard case .failure(.invalidRequest) = busy else { return XCTFail("\(busy)") }
    bench.reader.release()
    try await bench.finish()

    try await bench.driver.suspend(target: .standby).get()
    try await bench.run(turns: 50) { false }
    guard case .failure(.invalidRequest) = endpoint.powerOn(slot: 0) else { return XCTFail() }
    let twice = await bench.driver.suspend(target: .standby)
    guard case .failure(.invalidRequest) = twice else { return XCTFail("\(twice)") }
    // The state is still read.
    XCTAssertNotNil(bench.state())
    bench.reader.remove()
    bench.reader.settle()

    try await bench.driver.resume().get()
    try await bench.run { bench.state()?.presence == .empty }
    XCTAssertEqual(bench.state()?.presence, .empty)
    let again = await bench.driver.resume()
    guard case .failure(.invalidRequest) = again else { return XCTFail("\(again)") }
    bench.reader.insert(inserted)
    try await bench.run { bench.state()?.presence == .present }
    try endpoint.powerOn(slot: 0).get()
    try await bench.finish()
    let response = try await bench.exchange(command(0xd0))
    XCTAssertEqual(response, [0x90, 0x00])
    bench.assertClean()
  }

  func testStopClosesTheSession() async throws {
    let bench = try Bench(cards: [SimulatedSmartCard()])
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.endpoint)
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.link.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertTrue(bench.bus.sessions.isEmpty)
    guard case .failure(.deviceRemoved) = endpoint.state(slot: 0) else { return XCTFail() }
    guard case .failure(.deviceRemoved) = endpoint.powerOn(slot: 0) else { return XCTFail() }
    // Stopped twice, nothing more happens.
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.link.closed, 1)
    XCTAssertEqual(bench.driver.diagnostics(topic: ""), "not started")
  }

  func testAReaderPulledOutEndsItsEndpoint() async throws {
    let bench = try Bench(cards: [SimulatedSmartCard()])
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.endpoint)
    try endpoint.powerOn(slot: 0).get()
    try await bench.finish()
    bench.reader.hold()
    try endpoint.transmit(slot: 0, apdu: command(0xd0)).get()
    try await bench.run(turns: 20) { false }
    let changes = bench.environment.changes
    bench.bus.model.detach(port: 1)
    try await bench.run { bench.environment.releases == 1 }
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertGreaterThan(bench.environment.changes, changes)
    guard case .failure(.deviceRemoved) = endpoint.state(slot: 0) else { return XCTFail() }
    guard case .failure(.deviceRemoved) = endpoint.transmit(slot: 0, apdu: command(0xd0)) else {
      return XCTFail()
    }
  }

  func testPrepareForRemovalEndsTheEndpointBetweenOperations() async throws {
    let bench = try Bench(cards: [SimulatedSmartCard()])
    try await bench.start().get()
    let endpoint = try XCTUnwrap(bench.endpoint)
    try endpoint.powerOn(slot: 0).get()
    // An operation under way is left to end.
    try await bench.driver.prepareForRemoval().get()
    XCTAssertNotNil(bench.state())
    try await bench.finish()
    try await bench.driver.prepareForRemoval().get()
    guard case .failure(.deviceRemoved) = endpoint.state(slot: 0) else { return XCTFail() }
    guard case .failure(.deviceRemoved) = endpoint.powerOff(slot: 0) else { return XCTFail() }
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(bench.environment.releases, 1)
  }
}
