import NetworkInterface
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import TarwinNetWire
import UsbDeviceRing
import UsbHost
import UsbHostDriver
import UsbNetwork
import UsbNetworkSimulation
import UsbSimulation
import XCTest

/// The class driver as DeviceKit runs it: started through a `DriverContext`
/// on the node the USB core publishes for the adapter's communication
/// interface, with the manager's, the USB host's and the network stack's
/// sides recorded.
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

  final class SharedFrames: UsbNetworkFrameMemory, @unchecked Sendable {
    let inner: FrameMemory
    init(_ inner: FrameMemory) { self.inner = inner }
    func read(_ address: UInt64, count: Int) -> [UInt8]? { inner.read(address, count: count) }
    func write(_ address: UInt64, _ data: ArraySlice<UInt8>) -> Bool { inner.write(address, data) }
  }

  /// The simulated bus and the USB host driver's side of it.
  final class Bus: @unchecked Sendable {
    let adapter: SimulatedNetworkAdapter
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

    init(_ options: SimulatedNetworkAdapter.Options) throws {
      adapter = SimulatedNetworkAdapter(options)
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

  /// The driver process around the driver, and the stack's end of the ring.
  final class Environment: UsbNetworkEnvironment, @unchecked Sendable {
    let bus: Bus
    let usbRing = RingMemory()
    var frameRing: RingMemory?
    var toDriver: RingEndpoint?
    var fromDriver: RingEndpoint?
    var regionBytes: UnsafeMutableRawBufferPointer?
    let memory = FrameMemory(count: 64 * 2048)
    var stackSignals = 0
    var changes = 0
    var releases = 0
    var refuseInterface = false
    var epoch: UInt64 = 7

    init(bus: Bus) { self.bus = bus }
    deinit { regionBytes?.deallocate() }

    func sessionMemory(regionBytes count: Int) -> Result<UsbNetworkSessionMemory, DriverError> {
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      regionBytes = bytes
      return .success(
        UsbNetworkSessionMemory(ring: UsbRingMapping(usbRing.view), region: UsbTransferRegion(bytes)))
    }
    func interface(frameBacklog: Int) -> Result<UsbNetworkInterfaceGrant, DriverError> {
      if refuseInterface { return .failure(.outOfMemory) }
      let ring = RingMemory(count: UInt32(frameBacklog))
      frameRing = ring
      // The stack's ends, taken while the ring is fresh.
      toDriver = RingEndpoint(fresh: ring.view, completion: false, producer: true)
      fromDriver = RingEndpoint(fresh: ring.view, completion: true, producer: false)
      return .success(
        UsbNetworkInterfaceGrant(frames: ring.view, memory: SharedFrames(memory), epoch: epoch))
    }
    func awaitSession(milliseconds: UInt32) -> Bool {
      guard !bus.frozen else { return false }
      bus.turn()
      return true
    }
    func signalStack() { stackSignals += 1 }
    func interfaceChanged() { changes += 1 }
    func released() { releases += 1 }
  }

  /// The manager's side of the bootstrap channel for the interface's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let link: Link?
    var properties = [String: PropertyValue]()
    var registered: (family: String, endpoint: any NetworkInterfaceEndpoint)?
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
        let endpoint = implementation as? any NetworkInterfaceEndpoint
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
    let driver: UsbNetworkNodeDriver
    let function: UsbNetworkFunction
    private var nextID: UInt64 = 1
    private var slots: [UInt64: Int] = [:]
    private var nextSlot = 0
    private var free: [Int] = []
    var done: [NetFrameDone] = []

    init(
      _ options: SimulatedNetworkAdapter.Options = .init(), scope: UsbRingScope? = nil,
      interface: Int? = nil
    ) throws {
      bus = try Bus(options)
      function = try XCTUnwrap(
        UsbNetworkFunction.functions(
          configuration: bus.info.configuration, bytes: bus.info.configurationBytes
        ).first)
      link = Link(bus: bus, scope: scope ?? .interfaces(function.interfaces))
      // The node as the USB core describes it.
      let wanted = UInt64(interface ?? Int(function.controlInterface))
      let described = try XCTUnwrap(
        bus.info.interfaces.first { $0.properties["usb.interfaceNumber"]?.numeric == wanted })
      environment = Environment(bus: bus)
      manager = Manager(properties: described.properties, link: link)
      driver = UsbNetworkNodeDriver(environment: environment)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var endpoint: (any NetworkInterfaceEndpoint)? { manager.registered?.endpoint }

    /// One turn of every loop, as the signals would run them.
    func turn() {
      bus.turn()
      driver.sessionSignalled()
      _ = endpoint?.framesWaiting(queue: 0)
      var record = RingRecord()
      while environment.fromDriver != nil,
        case .transferred = environment.fromDriver!.pop(into: &record)
      {
        if let completion = NetFrameDone(record: record) { done.append(completion) }
      }
    }
    @discardableResult func run(turns: Int = 2000, until finished: () -> Bool) -> Bool {
      for _ in 0..<turns {
        if finished() { return true }
        turn()
      }
      return finished()
    }

    private func push(_ direction: NetDirection, bytes: [UInt8]?, count: Int) throws -> UInt64 {
      let slot: Int
      if let reused = free.popLast() {
        slot = reused
      } else {
        guard nextSlot < 64 else { throw DriverError.outOfMemory }
        slot = nextSlot
        nextSlot += 1
      }
      let address = environment.memory.base + UInt64(slot * 2048)
      if let bytes { _ = environment.memory.write(address, bytes[...]) }
      let id = nextID
      let frame = try XCTUnwrap(
        NetFrame(
          direction: direction, queue: 0, id: id, epoch: environment.epoch, iova: address,
          bytes: UInt32(count)))
      guard case .transferred = environment.toDriver!.push(frame.record()) else {
        free.append(slot)
        throw DriverError.outOfMemory
      }
      slots[id] = slot
      nextID += 1
      return id
    }
    func send(_ bytes: [UInt8]) throws -> UInt64 {
      try push(.transmit, bytes: bytes, count: bytes.count)
    }
    func post() throws -> UInt64 { try push(.receive, bytes: nil, count: 1514) }
    func bytes(of completion: NetFrameDone) -> [UInt8] {
      guard let slot = slots[completion.id] else { return [] }
      return environment.memory.read(
        environment.memory.base + UInt64(slot * 2048), count: Int(completion.bytes)) ?? []
    }

    /// Forgets the completions seen so far; their buffers can be lent again.
    func recycle() {
      for completion in done {
        if let slot = slots.removeValue(forKey: completion.id) { free.append(slot) }
      }
      done.removeAll(keepingCapacity: true)
    }

    func assertClean(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertEqual(bus.model.findings, [], file: file, line: line)
      XCTAssertEqual(bus.adapter.protocolErrors, [], file: file, line: line)
    }
  }

  private func ecm() -> SimulatedNetworkAdapter.Options {
    var options = SimulatedNetworkAdapter.Options()
    options.model = .ethernetControl
    return options
  }

  // MARK: Matching

  func testProbeAcceptsTheNodesItsManifestMatches() async throws {
    let bench = try Bench()
    let accepted = await bench.driver.probe(node: bench.manager.info)
    guard case .accept = accepted else { return XCTFail("\(accepted)") }
    // The manifest and the probe agree on what the driver is for.
    XCTAssertTrue(
      UsbNetworkNodeDriver.manifestEntry.matchDictionaries.contains {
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

  func testStartRegistersTheInterfaceTheDeviceDescribes() async throws {
    for options in [SimulatedNetworkAdapter.Options(), ecm()] {
      let bench = try Bench(options)
      let result = await bench.start()
      guard case .success = result else { return XCTFail("\(result)") }
      let endpoint = try XCTUnwrap(bench.endpoint)
      XCTAssertEqual(bench.manager.registered?.family, NetworkInterfaceFamily.familyName)
      let address = try XCTUnwrap(usbNetworkAddress(stringDescriptor: stringDescriptor(options.address)))
      XCTAssertEqual(endpoint.description.hardwareAddress.bytes, address)
      XCTAssertEqual(bench.manager.properties["net.macAddress"], .bytes(address))
      XCTAssertEqual(
        endpoint.description.maximumTransmissionUnit, Int(options.maxSegmentBytes) - 14)
      XCTAssertLessThanOrEqual(
        endpoint.description.minimumTransmissionUnit, endpoint.description.maximumTransmissionUnit)
      XCTAssertEqual(endpoint.description.queues, 1)
      XCTAssertEqual(endpoint.description.wakeOnPattern, options.remoteWake)
      XCTAssertNotNil(bench.bus.adapter.packetFilter)
      XCTAssertEqual(bench.bus.opened, 1)
      bench.assertClean()
    }
  }

  private func stringDescriptor(_ text: String) -> [UInt8] {
    var bytes: [UInt8] = [UInt8(2 + 2 * text.utf16.count), 3]
    for unit in text.utf16 { bytes += [UInt8(unit & 0xff), UInt8(unit >> 8)] }
    return bytes
  }

  func testFramesFlowBothWaysThroughTheRegisteredInterface() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let outgoing = (0..<12).map { frame(60 + 97 * $0, seed: $0) }
    var sent: [UInt64] = []
    for bytes in outgoing { sent.append(try bench.send(bytes)) }
    XCTAssertTrue(bench.run { bench.done.filter { $0.direction == .transmit }.count == sent.count })
    XCTAssertEqual(bench.bus.adapter.sent, outgoing)

    let incoming = (0..<9).map { frame(64 + 131 * $0, seed: 100 + $0) }
    for _ in incoming { _ = try bench.post() }
    for bytes in incoming { bench.bus.adapter.receive(bytes) }
    XCTAssertTrue(bench.run { bench.done.filter { $0.direction == .receive }.count == incoming.count })
    XCTAssertEqual(bench.done.filter { $0.direction == .receive }.map { bench.bytes(of: $0) }, incoming)

    let counters = try XCTUnwrap(try? bench.endpoint?.counters().get())
    XCTAssertEqual(counters.framesSent, UInt64(outgoing.count))
    XCTAssertEqual(counters.framesReceived, UInt64(incoming.count))
    XCTAssertEqual(counters.bytesSent, UInt64(outgoing.reduce(0) { $0 + $1.count }))
    XCTAssertEqual(counters.bytesReceived, UInt64(incoming.reduce(0) { $0 + $1.count }))
    // Both peers were woken, not polled.
    XCTAssertGreaterThan(bench.bus.signals, 0)
    XCTAssertGreaterThan(bench.environment.stackSignals, 0)
    bench.assertClean()
  }

  func testReceiveFilterIsEnforcedInSoftwareBeyondTheHardwarePrefix() async throws {
    let bench = try Bench(ecm())
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    guard case .success = endpoint.setReceiveFilter(NetworkReceiveFilter(multicast: [])) else {
      return XCTFail("empty group filter refused")
    }

    var groupFrame = frame(180, seed: 61)
    groupFrame.replaceSubrange(0..<6, with: [0x01, 0, 0x5e, 0, 0, 9])
    var foreignUnicast = frame(181, seed: 62)
    foreignUnicast.replaceSubrange(0..<6, with: [0x02, 0, 0, 0, 0, 9])
    var broadcast = frame(182, seed: 63)
    broadcast.replaceSubrange(0..<6, with: [0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
    for _ in 0..<3 { _ = try bench.post() }
    bench.bus.adapter.receive(groupFrame)
    bench.bus.adapter.receive(foreignUnicast)
    bench.bus.adapter.receive(broadcast)
    XCTAssertTrue(bench.run { bench.done.contains { $0.direction == .receive } })
    let first = bench.done.filter { $0.direction == .receive }.map { bench.bytes(of: $0) }
    XCTAssertEqual(first, [broadcast])

    // The adapter model passes every frame to the host even after its
    // imperfect hardware filter is programmed. The driver still owns the
    // exact residual family filter, so a listed group now passes without a
    // foreign unicast ever becoming network input.
    let group = NetworkHardwareAddress(0x01, 0, 0x5e, 0, 0, 9)
    guard case .success = endpoint.setReceiveFilter(NetworkReceiveFilter(multicast: [group])) else {
      return XCTFail("group filter refused")
    }
    _ = try bench.post()
    bench.bus.adapter.receive(groupFrame)
    bench.bus.adapter.receive(foreignUnicast)
    XCTAssertTrue(
      bench.run { bench.done.filter { $0.direction == .receive }.count == 2 })
    let all = bench.done.filter { $0.direction == .receive }.map { bench.bytes(of: $0) }
    XCTAssertEqual(all, [broadcast, groupFrame])
    bench.assertClean()
  }

  /// Benchmark: a frame through the registered interface costs the same
  /// number of turns after tens of thousands as at the start. The time is
  /// printed.
  func testFrameCostThroughTheInterfaceStaysFlat() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let clock = ContinuousClock()
    let sizes = [60, 590, 1514, 128, 1024, 342]
    var lent = 0

    func batch(_ count: Int, seed: Int) -> (turns: Int, time: Duration) {
      let sentBefore = bench.bus.adapter.sent.count
      var next = 0
      var fed = 0
      var got = 0
      var matched = true
      var turns = 0
      let time = clock.measure {
        bench.run(turns: 400_000) {
          turns += 1
          for completion in bench.done where completion.direction == .receive {
            let expected = frame(sizes[(got + 3) % sizes.count], seed: seed - got)
            matched = matched && got < count && bench.bytes(of: completion) == expected
            got += 1
            lent -= 1
          }
          bench.recycle()
          while fed < count, bench.bus.adapter.framesWaiting < 16 {
            bench.bus.adapter.receive(frame(sizes[(fed + 3) % sizes.count], seed: seed - fed))
            fed += 1
          }
          while lent < 16, (try? bench.post()) != nil { lent += 1 }
          while next < count, next - (bench.bus.adapter.sent.count - sentBefore) < 16,
            (try? bench.send(frame(sizes[next % sizes.count], seed: seed + next))) != nil
          { next += 1 }
          return got == count && bench.bus.adapter.sent.count - sentBefore == count
        }
      }
      XCTAssertTrue(matched, "received frames differ from what the network delivered")
      XCTAssertEqual(got, count)
      return (turns, time)
    }

    _ = batch(500, seed: 1)
    let early = batch(2000, seed: 10_000)
    _ = batch(20_000, seed: 100_000)
    let late = batch(2000, seed: 1_000_000)
    let counters = try XCTUnwrap(try? bench.endpoint?.counters().get())
    XCTAssertEqual(counters.framesSent, 24_500)
    XCTAssertEqual(counters.framesReceived, 24_500)
    XCTAssertEqual(counters.transmitErrors + counters.receiveErrors, 0)
    bench.assertClean()
    print(
      "node driver: 2000 frames each way in \(late.turns) turns, \(late.time / 4000) a frame",
      "(\(early.turns) turns, \(early.time / 4000) early) after 24500 frames each way")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }

  func testLinkAndSpeedReachTheStack() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    XCTAssertTrue(endpoint.description.reportsLink)
    XCTAssertEqual(try endpoint.link().get().connected, false)
    bench.bus.adapter.linkChanged(connected: true)
    bench.bus.adapter.speedChanged(receive: 1_000_000_000, transmit: 100_000_000)
    XCTAssertTrue(
      bench.run { (try? endpoint.link().get())?.transmitBitsPerSecond == 100_000_000 })
    XCTAssertEqual(
      try endpoint.link().get(),
      NetworkLink(
        connected: true, receiveBitsPerSecond: 1_000_000_000, transmitBitsPerSecond: 100_000_000))
    let told = bench.environment.changes
    XCTAssertGreaterThan(told, 0)
    bench.bus.adapter.linkChanged(connected: false)
    XCTAssertTrue(bench.run { (try? endpoint.link().get())?.connected == false })
    XCTAssertEqual(try endpoint.link().get(), NetworkLink(connected: false))
    XCTAssertGreaterThan(bench.environment.changes, told)
    bench.assertClean()
  }

  func testADeviceWithoutNotificationsIsConnected() async throws {
    var options = ecm()
    options.notifies = false
    let bench = try Bench(options)
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    XCTAssertFalse(endpoint.description.reportsLink)
    XCTAssertEqual(try endpoint.link().get().connected, true)
  }

  func testReceiveFilterReachesTheDevice() async throws {
    let bench = try Bench(ecm())
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    let groups: [NetworkHardwareAddress] = [
      NetworkHardwareAddress(0x01, 0, 0x5e, 0, 0, 1),
      NetworkHardwareAddress(0x33, 0x33, 0, 0, 0, 1),
    ]
    let before = bench.bus.adapter.packetFilter
    guard case .success = endpoint.setReceiveFilter(NetworkReceiveFilter(multicast: groups)) else {
      return XCTFail("filter refused")
    }
    XCTAssertTrue(bench.run { bench.bus.adapter.multicast == groups.map(\.bytes) })
    guard case .success = endpoint.setReceiveFilter(NetworkReceiveFilter(promiscuous: true)) else {
      return XCTFail("filter refused")
    }
    XCTAssertTrue(
      bench.run { bench.bus.adapter.packetFilter.map { $0 & 1 == 1 } ?? false },
      "filter was \(String(describing: before)), is \(String(describing: bench.bus.adapter.packetFilter))")
    // An individual address is not a group to listen to.
    guard
      case .failure(.invalidRequest) = endpoint.setReceiveFilter(
        NetworkReceiveFilter(multicast: [NetworkHardwareAddress(0x02, 0, 0, 0, 0, 1)]))
    else { return XCTFail("an individual address was accepted") }
    guard case .failure(.invalidRequest) = endpoint.framesWaiting(queue: 1) else {
      return XCTFail("a queue the interface does not have was accepted")
    }
    bench.assertClean()
  }

  // MARK: Refusals

  func testStartFailuresLeaveNothingBehind() async throws {
    // The node reaches only the communication interface.
    var bench = try Bench(scope: .interfaces([0]))
    if bench.function.interfaces != [0] {
      let result = await bench.start()
      guard case .failure(.unsupported) = result else { return XCTFail("\(result)") }
      XCTAssertEqual(bench.bus.opened, 0)
    }
    // The stack grants no interface.
    bench = try Bench()
    bench.environment.refuseInterface = true
    var result = await bench.start()
    XCTAssertEqual(result.failure, .outOfMemory)
    XCTAssertEqual(bench.bus.opened, 0)
    XCTAssertEqual(bench.environment.releases, 1)
    // The host opens no session.
    bench = try Bench()
    bench.link.refuse = true
    result = await bench.start()
    XCTAssertEqual(result.failure, .outOfMemory)
    XCTAssertEqual(bench.environment.releases, 1)
    // The grant has no epoch.
    bench = try Bench()
    bench.environment.epoch = 0
    result = await bench.start()
    guard case .failure(.invalidRequest) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(bench.bus.opened, bench.bus.closed)
    XCTAssertEqual(bench.environment.releases, 1)
    // The manager refuses the registration.
    bench = try Bench()
    bench.manager.refuseRegistration = true
    result = await bench.start()
    guard case .failure(.invalidRequest) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(bench.bus.opened, 1)
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    // The node offers no `UsbDevice`.
    let orphan = Manager(properties: bench.manager.info.properties, link: nil)
    let driver = UsbNetworkNodeDriver(environment: bench.environment)
    let orphaned = await driver.start(context: DriverContext(backend: orphan), restart: nil)
    guard case .failure(.unsupported) = orphaned else { return XCTFail("\(orphaned)") }
  }

  func testADeviceThatNeverAnswersIsGivenUp() async throws {
    let bench = try Bench()
    bench.bus.frozen = true
    let result = await bench.start()
    XCTAssertEqual(result.failure, .deviceNotResponding)
    XCTAssertNil(bench.endpoint)
    XCTAssertEqual(bench.bus.opened, 1)
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
  }

  func testAMalformedAddressFailsTheStart() async throws {
    var options = SimulatedNetworkAdapter.Options()
    options.address = "0A1B2C3D4E"
    let bench = try Bench(options)
    let result = await bench.start()
    guard case .failure = result else { return XCTFail("started with a ten-digit address") }
    XCTAssertNil(bench.endpoint)
    XCTAssertEqual(bench.bus.opened, bench.bus.closed)
    XCTAssertEqual(bench.environment.releases, 1)
  }

  func testStartingTwiceIsRefused() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let again = await bench.start()
    guard case .failure(.invalidRequest) = again else { return XCTFail("\(again)") }
    XCTAssertEqual(bench.bus.opened, 1)
  }

  // MARK: Power and removal

  func testSuspendTakesTransfersOffTheBusAndResumePutsThemBack() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let session = try XCTUnwrap(bench.bus.sessions.values.first)
    XCTAssertTrue(bench.run { session.outstanding > 0 })
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .on) else {
      return XCTFail("suspended to on")
    }
    guard case .failure(.invalidRequest) = await bench.driver.resume() else {
      return XCTFail("resumed while running")
    }
    guard case .success = await bench.driver.suspend(target: .standby) else {
      return XCTFail("did not suspend")
    }
    XCTAssertTrue(bench.run { session.outstanding == 0 })
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .standby) else {
      return XCTFail("suspended twice")
    }
    // A frame sent meanwhile waits, and leaves after the resume.
    let waiting = frame(300, seed: 5)
    _ = try bench.send(waiting)
    bench.run(turns: 50) { false }
    XCTAssertEqual(bench.bus.adapter.sent, [])
    guard case .success = await bench.driver.resume() else { return XCTFail("did not resume") }
    XCTAssertTrue(bench.run { bench.bus.adapter.sent == [waiting] })
    bench.assertClean()
  }

  func testRemoteWakeCarriesFramesThroughTheRegisteredInterface() async throws {
    var options = SimulatedNetworkAdapter.Options()
    options.remoteWake = true
    let bench = try Bench(options)
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    XCTAssertEqual(bench.manager.info.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(UsbNetworkNodeDriver.manifestEntry.power.wakeEvents, ["network"])
    XCTAssertEqual(try XCTUnwrap(bench.endpoint).description.wakeOnPattern, true)
    let session = try XCTUnwrap(bench.bus.sessions.values.first)
    XCTAssertTrue(bench.run { session.outstanding > 0 })
    guard case .success = await bench.driver.suspend(target: .standby) else {
      return XCTFail("did not suspend")
    }
    XCTAssertTrue(bench.run { session.outstanding == 0 })
    XCTAssertTrue(
      try bench.bus.controller.suspend(slot: bench.bus.info.slot, remoteWakeup: true).get())
    XCTAssertTrue(bench.bus.adapter.suspended && bench.bus.adapter.remoteWakeArmed)

    // A frame in either direction waits while the adapter sleeps. Network
    // input wakes it, and the registered interface carries both directions
    // without waiting for a host resume of the node.
    let outgoing = frame(280, seed: 31)
    let incoming = frame(420, seed: 32)
    _ = try bench.send(outgoing)
    _ = try bench.post()
    bench.run(turns: 20) { false }
    XCTAssertEqual(bench.bus.adapter.sent, [])
    bench.bus.adapter.receive(incoming)
    XCTAssertTrue(
      bench.run {
        bench.bus.adapter.sent == [outgoing]
          && bench.done.contains { $0.direction == .receive }
      })
    let received = try XCTUnwrap(bench.done.first { $0.direction == .receive })
    XCTAssertEqual(bench.bytes(of: received), incoming)
    XCTAssertFalse(bench.bus.adapter.remoteWakeArmed)
    bench.assertClean()
  }

  func testUnpluggingEndsTheInterface() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    let lent = try bench.send(frame(200, seed: 1))
    bench.bus.model.detach(port: 1)
    XCTAssertTrue(bench.run { endpoint.link().failure == .deviceRemoved })
    XCTAssertEqual(endpoint.counters().failure, .deviceRemoved)
    XCTAssertEqual(endpoint.setReceiveFilter(NetworkReceiveFilter()).failure, .deviceRemoved)
    XCTAssertEqual(endpoint.framesWaiting(queue: 0).failure, .deviceRemoved)
    XCTAssertGreaterThan(bench.environment.changes, 0)
    // What the stack lent came back, or never left the ring.
    XCTAssertTrue(bench.done.allSatisfy { $0.id == lent })
    let suspended = await bench.driver.suspend(target: .standby)
    XCTAssertEqual(suspended.failure, .deviceRemoved)
    guard case .success = await bench.driver.stop(reason: .removed) else {
      return XCTFail("stop failed")
    }
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
  }

  func testStopClosesTheSessionOnceAndTheDriverStartsAgain() async throws {
    let bench = try Bench()
    guard case .success = await bench.start() else { return XCTFail("did not start") }
    let endpoint = try XCTUnwrap(bench.endpoint)
    guard case .success = await bench.driver.prepareForRemoval() else {
      return XCTFail("not prepared")
    }
    XCTAssertEqual(endpoint.link().failure, .deviceRemoved)
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("stop failed")
    }
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("second stop failed")
    }
    XCTAssertEqual(bench.bus.closed, 1)
    XCTAssertEqual(bench.environment.releases, 1)
    XCTAssertEqual(bench.bus.sessions.count, 0)
    XCTAssertEqual(endpoint.framesWaiting(queue: 0).failure, .deviceRemoved)
    bench.driver.sessionSignalled()
    XCTAssertEqual(bench.environment.releases, 1)
    bench.assertClean()
  }
}

extension Result {
  fileprivate var failure: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
