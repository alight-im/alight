import HIDInput
import HIDSensors
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver
import XCTest

/// The xHCI driver as DeviceKit runs it: started through a `DriverContext`
/// on QEMU's controller, with the manager's, the input service's and a
/// class driver's sides recorded.
final class DriverTests: XCTestCase {
  /// The kernel's side of the interrupt: masked from delivery to completion.
  final class Line: InterruptSourceBackend, @unchecked Sendable {
    var bound: (port: UInt64, key: UInt64)?
    var completions = 0
    var refuse = false
    func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
      if refuse { return .failure(.outOfMemory) }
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

  /// The input service's end of one HID interface's ring.
  final class Stream {
    let memory = RingMemory()
    var consumer: RingEndpoint
    var reader = InputReportReader(stride: 64)
    /// Everything taken from the ring, for examining metadata after a test
    /// has decoded the reports themselves.
    var history: [InputEvent] = []
    init() { consumer = memory.consumer() }
    func events() -> [InputEvent] {
      var events: [InputEvent] = []
      var record = RingRecord()
      while case .transferred = consumer.pop(into: &record) {
        if let event = reader.accept(record) { events.append(event) }
      }
      history.append(contentsOf: events)
      return events
    }
  }

  /// Registers that count how often the driver touches them.
  final class Counted: MmioRegisterBackend, @unchecked Sendable {
    let inner: any MmioRegisterBackend
    var accesses = 0
    init(_ inner: any MmioRegisterBackend) { self.inner = inner }
    var byteCount: UInt64 { inner.byteCount }
    func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering)
      -> Result<UInt64, DriverError>
    {
      accesses += 1
      return inner.load(offset: offset, width: width, ordering: ordering)
    }
    func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
      -> Result<Void, DriverError>
    {
      accesses += 1
      return inner.store(offset: offset, width: width, value: value, ordering: ordering)
    }
  }

  /// The driver process around the driver.
  final class Environment: UsbHostEnvironment, @unchecked Sendable {
    let machine: Machine?
    let block: Counted
    let line = Line()
    /// Every ring the driver asked for, by slot and interface, oldest first.
    var streams: [UInt16: [Stream]] = [:]
    var inputSignals = 0
    var clientSignals: [UInt16] = []
    var refuseStreams = false

    init(machine: Machine?, registers: any MmioRegisterBackend) {
      self.machine = machine
      block = Counted(registers)
    }
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .success(block)
    }
    func memory(_ slot: DeviceSlotHandle) -> Result<any UsbDmaMemory, DriverError> {
      machine.map { .success($0) } ?? .failure(.deviceRemoved)
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource, DriverError> {
      .success(InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: line))
    }
    func delay() -> any UsbDelay { machine ?? Machine.Still() }
    func monotonicNanoseconds() -> UInt64 {
      // The system clock need not share the controller frame counter's epoch.
      5_000_000_000_000 + (machine?.waited ?? 0) * 1000
    }
    func inputStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
      -> InputReportWriter
    {
      if refuseStreams { throw .outOfMemory }
      let stream = Stream()
      streams[UInt16(device.slot) << 8 | UInt16(interface), default: []].append(stream)
      return stream.memory.writer(device: UInt16(device.slot))
    }
    func signalInput(slot: UInt8, interface: UInt8) { inputSignals += 1 }
    func sensorStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
      -> SensorSampleWriter
    { throw .unsupported("no emulated device is a sensor hub") }
    func signalSensors(slot: UInt8, interface: UInt8) {}
    func signalClient(session: UInt16) { clientSignals.append(session) }
    /// The newest ring of the only stream there is for a kind of device.
    func events() -> [InputEvent] { streams.values.flatMap { $0.last?.events() ?? [] } }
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
    var endpoints: [NodeHandle: any Sendable] = [:]
    var families: [NodeHandle: String] = [:]

    init(properties: [String: PropertyValue] = ["pci.class": .u64(0x0c0330)]) {
      info = NodeInfo(
        id: 9, stableID: StableNodeID(high: 1, low: 2), name: "xhci", provider: 1, families: [],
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
      families[child] = nil
    }
    func setProperty(key: String, value: PropertyValue) { properties[key] = value }
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      guard children[node] != nil || node.rawValue == info.id else {
        return .failure(.invalidRequest("not a node of this driver"))
      }
      endpoints[node] = implementation
      families[node] = family
      return .success(FamilyEndpoint(rawValue: node.rawValue)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      .failure(.invalidRequest("the controller uses no family"))
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { Silent() }
    func log() -> any DriverLog { Silent() }

    var own: NodeHandle { NodeHandle(rawValue: info.id)! }
    func nodes(family: String) -> [NodeHandle] {
      families.filter { $0.value == family }.map(\.key).sorted { $0.rawValue < $1.rawValue }
    }
    func nodes(_ key: String, _ value: UInt64) -> [NodeHandle] {
      children.filter { $0.value.properties[key] == .u64(value) }.map(\.key)
        .sorted { $0.rawValue < $1.rawValue }
    }
    func input(_ node: NodeHandle) throws -> any InputDeviceEndpoint {
      try XCTUnwrap(endpoints[node] as? any InputDeviceEndpoint)
    }
    func device(_ node: NodeHandle) throws -> any UsbDeviceEndpoint {
      try XCTUnwrap(endpoints[node] as? any UsbDeviceEndpoint)
    }
    func host() throws -> any UsbHostEndpoint {
      try XCTUnwrap(endpoints[own] as? any UsbHostEndpoint)
    }
  }

  private struct Bench {
    let machine: Machine
    let environment: Environment
    let manager = Manager()
    let driver: XHCIHostDriver
    let operational: UInt64

    init(_ devices: [String], extra: [String] = [], retaining: Bool = false) throws {
      machine = try Machine(devices: devices, extra: extra)
      environment = Environment(
        machine: machine, registers: retaining ? try RetainingRegisters(machine) : machine.registers)
      driver = XHCIHostDriver(environment: environment, port: 70, key: 71)
      operational = try machine.registers.load(offset: 0, width: .u32, ordering: .relaxed).get() & 0xff
    }
    func start() async throws {
      try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    }
    func status() throws -> UInt64 {
      try machine.registers.load(offset: operational + 4, width: .u32, ordering: .relaxed).get()
    }
    /// Whether the controller holds its interrupt line up: it has an event
    /// to report and interrupts are enabled.
    func asserted() throws -> Bool {
      let command = try machine.registers.load(offset: operational, width: .u32, ordering: .relaxed)
        .get()
      return try status() & 1 << 3 != 0 && command & 1 << 2 != 0
    }
    /// What the kernel does while the controller has something to say: one
    /// notification per raised line (a masked line raises none).
    func pump(_ turns: Int = 20) throws {
      for _ in 0..<turns {
        machine.wait(microseconds: 2000)
        guard try asserted() else { continue }
        let before = environment.line.completions
        driver.interruptDelivered()
        if environment.line.completions == before { return }
      }
    }
    /// The keys held down in each report the input service received.
    func keys(_ node: NodeHandle) throws -> [Set<UInt32>] {
      let layout = try HIDReportDescriptor(bytes: try manager.input(node).reportDescriptor)
      return try environment.events().map { event in
        let report = try HIDReport(event.report, kind: .input, descriptor: layout)
        var usages: Set<UInt32> = []
        report.forEachControl(in: layout) { usage, value, _ in
          if value != 0, usage.rawValue >> 16 == 7 { usages.insert(usage.rawValue & 0xffff) }
        }
        return usages
      }
    }
  }

  private func refused(
    _ result: Result<some Any, DriverError>, with expected: DriverError? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .failure(let error) = result else {
      return XCTFail("the request was served", file: file, line: line)
    }
    if let expected { XCTAssertEqual(error, expected, file: file, line: line) }
  }

  func testStartPublishesTheBusAndAKeyReachesTheInputService() async throws {
    let bench = try Bench([
      "usb-hub,bus=xhci.0,port=1", "usb-kbd,bus=xhci.0,port=1.2", "usb-mouse,bus=xhci.0,port=2",
    ])
    defer { bench.machine.stop() }
    try await bench.start()
    XCTAssertEqual(bench.environment.line.bound?.port, 70)
    XCTAssertEqual(bench.environment.line.bound?.key, 71)
    XCTAssertEqual(bench.manager.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(bench.manager.families[bench.manager.own], "UsbHost")
    XCTAssertEqual(try bench.manager.host().devices().get().count, 3)

    // A node for each device and each interface, each at its own address.
    let manager = bench.manager
    XCTAssertEqual(manager.children.count, 5)
    XCTAssertEqual(Set(manager.children.values.map(\.busLocalAddress)).count, 5)
    let keyboard = try XCTUnwrap(manager.nodes("hid.usage", 6).first)
    let mouse = try XCTUnwrap(manager.nodes("hid.usage", 2).first)
    XCTAssertEqual(manager.families[keyboard], "Input")
    XCTAssertEqual(manager.families[mouse], "Input")
    XCTAssertEqual(manager.children[keyboard]?.properties["usb.interfaceClass"], .u64(3))
    // The hub is the core's own, and devices bound here are not offered whole.
    XCTAssertTrue(manager.nodes(family: "UsbDevice").isEmpty)

    XCTAssertTrue(bench.environment.events().isEmpty)  // the input service sleeps
    try bench.machine.key("a", down: true)
    try bench.pump()
    try bench.machine.key("a", down: false)
    try bench.pump()
    XCTAssertEqual(try bench.keys(keyboard), [[0x04], []])
    let stamps = bench.environment.streams.values.flatMap { $0.last?.history ?? [] }.map(
      \.timestampNanoseconds)
    guard stamps.count == 2 else { return XCTFail("the two key reports did not arrive") }
    XCTAssertTrue(stamps.allSatisfy { $0 >= 5_000_000_000_000 })
    XCTAssertLessThan(stamps[0], stamps[1])
    XCTAssertGreaterThan(bench.environment.inputSignals, 0)
    XCTAssertGreaterThan(bench.environment.line.completions, 0)
    // The controller was acknowledged before the line was unmasked.
    XCTAssertFalse(try bench.asserted())

    // An output report lights a lock light on the device.
    try manager.input(keyboard).send([0x02], kind: .output).get()
    XCTAssertFalse(bench.driver.diagnostics(topic: "state").isEmpty)
  }

  func testAClassDriverReachesItsInterfaceUntilTheDeviceIsUnplugged() async throws {
    let bench = try Bench(
      ["usb-storage,bus=xhci.0,port=1,drive=disk,id=stick"],
      extra: ["-drive", "if=none,id=disk,driver=null-co,size=1M,read-zeroes=on"])
    defer { bench.machine.stop() }
    try await bench.start()
    let manager = bench.manager
    let offered = manager.nodes(family: "UsbDevice")
    XCTAssertEqual(offered.count, 2)  // the device and its one interface
    let node = try XCTUnwrap(manager.nodes("usb.interfaceClass", 8).first)
    let endpoint = try manager.device(node)
    guard case .interfaces = endpoint.scope else { return XCTFail("an interface node") }

    let ring = RingMemory()
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { bytes.deallocate() }
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(bytes)
    let session = try endpoint.open(ring: UsbRingMapping(ring.view), region: region).get()
    guard var client = UsbDeviceRingClient(ring: ring.view) else { return XCTFail("no ring") }
    XCTAssertNil(client.next().completion)  // the class driver sleeps on its ring

    let descriptor = UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0)
    guard case .transferred = client.control(descriptor, offset: 64, length: 18, tag: 7) else {
      return XCTFail("the request ring is full")
    }
    try endpoint.requestsWaiting(session: session).get()
    var done: UsbRingCompletion?
    for _ in 0..<50 where done == nil {
      try bench.pump(2)
      done = client.next().completion
    }
    XCTAssertEqual(done?.tag, 7)
    XCTAssertEqual(done?.transferred, 18)
    let read = try XCTUnwrap(region.read(offset: 64, count: 18))
    XCTAssertEqual(
      manager.children[node]?.properties["usb.vendor"],
      .u64(UInt64(read[8]) | UInt64(read[9]) << 8))
    XCTAssertTrue(bench.environment.clientSignals.contains(session))
    // A session is its opener's: the device node's endpoint cannot drive it.
    let whole = try manager.device(try XCTUnwrap(offered.first { $0 != node }))
    refused(whole.requestsWaiting(session: session))

    // Unplugged: the nodes go, and the endpoint answers for no later device.
    try bench.machine.unplug(id: "stick")
    try bench.pump(100)
    XCTAssertTrue(manager.children.isEmpty)
    refused(endpoint.requestsWaiting(session: session), with: .deviceRemoved)
    refused(endpoint.open(ring: UsbRingMapping(RingMemory().view), region: region), with: .deviceRemoved)
    XCTAssertEqual(try manager.host().devices().get().count, 0)

    // What is plugged in next is a new device with nodes of its own.
    try bench.machine.plug("usb-kbd", id: "late", port: "1")
    try bench.pump(200)
    XCTAssertEqual(manager.nodes(family: "Input").count, 1)
    refused(endpoint.open(ring: UsbRingMapping(RingMemory().view), region: region), with: .deviceRemoved)
  }

  func testSleepKeepsTheBusAndTheWakingKeyIsDelivered() async throws {
    let bench = try Bench(["usb-kbd,bus=xhci.0,port=1"], retaining: true)
    defer { bench.machine.stop() }
    try await bench.start()
    let keyboard = try XCTUnwrap(bench.manager.nodes(family: "Input").first)
    XCTAssertTrue(bench.environment.events().isEmpty)
    refused(await bench.driver.suspend(target: .on))
    try await bench.driver.suspend(target: .off).get()
    XCTAssertEqual(try bench.status() & 1, 1)  // halted
    refused(try bench.manager.input(keyboard).send([0x02], kind: .output))

    bench.machine.wait(microseconds: 3_000_000)
    try bench.machine.key("a", down: true)
    bench.machine.wait(microseconds: 300_000)
    // The wake: nothing is read and the line stays masked until resume.
    let completions = bench.environment.line.completions
    let touched = bench.environment.block.accesses
    bench.driver.interruptDelivered()
    XCTAssertEqual(bench.environment.line.completions, completions)
    XCTAssertEqual(bench.environment.block.accesses, touched)

    try await bench.driver.resume().get()
    XCTAssertEqual(bench.environment.line.completions, completions + 1)
    try bench.pump()
    // Same device, same node, and the key that woke it.
    XCTAssertEqual(bench.manager.nodes(family: "Input"), [keyboard])
    XCTAssertEqual(try bench.keys(keyboard).first, [0x04])
    try bench.manager.input(keyboard).send([0x02], kind: .output).get()
  }

  func testADeviceSleepsAndWakesThroughTheHostFamily() async throws {
    let bench = try Bench(["usb-kbd,bus=xhci.0,port=1"])
    defer { bench.machine.stop() }
    try await bench.start()
    let keyboard = try XCTUnwrap(bench.manager.nodes(family: "Input").first)
    let host = try bench.manager.host()
    let slot = try XCTUnwrap(try host.devices().get().first?.slot)
    XCTAssertTrue(bench.environment.events().isEmpty)
    _ = try host.suspend(slot: slot, remoteWakeup: false).get()
    refused(host.suspend(slot: slot &+ 9, remoteWakeup: false), with: .deviceRemoved)
    try bench.pump(5)
    try host.resume(slot: slot).get()
    try bench.machine.key("b", down: true)
    try bench.pump()
    XCTAssertEqual(try bench.keys(keyboard).last, [0x05])
  }

  func testStoppingHaltsTheControllerAndWithdrawsTheBus() async throws {
    let bench = try Bench(["usb-kbd,bus=xhci.0,port=1"])
    defer { bench.machine.stop() }
    try await bench.start()
    let keyboard = try XCTUnwrap(bench.manager.nodes(family: "Input").first)
    let endpoint = try bench.manager.input(keyboard)
    let host = try bench.manager.host()
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertTrue(bench.manager.children.isEmpty)
    XCTAssertEqual(try bench.status() & 1, 1)
    // Nothing the device does raises the line again.
    try bench.machine.key("a", down: true)
    bench.machine.wait(microseconds: 50_000)
    XCTAssertFalse(try bench.asserted())
    refused(endpoint.send([0x02], kind: .output))
    refused(host.suspend(slot: 1, remoteWakeup: false))
    // A stopped driver takes no interrupt and stops again without harm.
    let touched = bench.environment.block.accesses
    bench.driver.interruptDelivered()
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.environment.block.accesses, touched)
  }

  func testARemovedControllerIsNeverTouchedAgain() async throws {
    let bench = try Bench(["usb-kbd,bus=xhci.0,port=1"])
    defer { bench.machine.stop() }
    try await bench.start()
    let keyboard = try XCTUnwrap(bench.manager.nodes(family: "Input").first)
    let endpoint = try bench.manager.input(keyboard)
    let host = try bench.manager.host()
    let touched = bench.environment.block.accesses
    let exchanged = bench.machine.exchanges
    try await bench.driver.stop(reason: .removed).get()
    refused(endpoint.read(.feature, reportID: 0), with: .deviceRemoved)
    refused(host.devices(), with: .deviceRemoved)
    XCTAssertTrue(bench.manager.children.isEmpty)
    XCTAssertEqual(bench.environment.block.accesses, touched)
    XCTAssertEqual(bench.machine.exchanges, exchanged)
  }

  func testPreparingForRemovalClosesTheServiceBeforeTheControllerGoes() async throws {
    let bench = try Bench(["usb-kbd,bus=xhci.0,port=1"])
    defer { bench.machine.stop() }
    try await bench.start()
    let keyboard = try XCTUnwrap(bench.manager.nodes(family: "Input").first)
    let endpoint = try bench.manager.input(keyboard)
    try await bench.driver.prepareForRemoval().get()
    XCTAssertEqual(try bench.status() & 1, 1)
    refused(endpoint.send([0x02], kind: .output))
    // The nodes stay until the device is gone.
    XCTAssertFalse(bench.manager.children.isEmpty)
    let touched = bench.environment.block.accesses
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(bench.environment.block.accesses, touched)
    XCTAssertTrue(bench.manager.children.isEmpty)
  }

  func testStartFailsClosed() async throws {
    let bench = try Bench(["usb-kbd,bus=xhci.0,port=1"])
    defer { bench.machine.stop() }
    // No slot, or not a controller: nothing is touched.
    bench.manager.hasSlot = false
    refused(await bench.driver.start(context: DriverContext(backend: bench.manager), restart: nil))
    let stranger = Manager(properties: ["pci.class": .u64(0x0c0320)])
    refused(await bench.driver.start(context: DriverContext(backend: stranger), restart: nil))
    XCTAssertEqual(bench.environment.block.accesses, 0)

    // The interrupt cannot be bound: the controller is left halted.
    bench.manager.hasSlot = true
    bench.environment.line.refuse = true
    refused(await bench.driver.start(context: DriverContext(backend: bench.manager), restart: nil))
    XCTAssertEqual(try bench.status() & 1, 1)
    XCTAssertTrue(bench.manager.children.isEmpty)

    // A HID interface with no way to the input service stays visible for
    // another driver, and the controller still starts.
    bench.environment.line.refuse = false
    bench.environment.refuseStreams = true
    try await bench.start()
    XCTAssertTrue(bench.manager.nodes(family: "Input").isEmpty)
    XCTAssertEqual(bench.manager.nodes(family: "UsbDevice").count, 2)
    refused(await bench.driver.start(context: DriverContext(backend: bench.manager), restart: nil))
  }

  func testProbeAndManifestAgreeOnTheControllerNode() async {
    let driver = XHCIHostDriver(
      environment: Environment(machine: nil, registers: Blank()), port: 1, key: 2)
    func node(_ properties: [String: PropertyValue]) -> NodeInfo {
      Manager(properties: properties).info
    }
    let entry = XHCIHostDriver.manifestEntry
    let cases: [[String: PropertyValue]] = [
      ["pci.class": .u64(0x0c0330)], ["pci.class": .u64(0x0c0320)],
      ["dt.compatible": .string("generic-xhci")],
      ["dt.compatible": .string("ns16550a")], ["acpi.hid": .string("PNP0D10")],
      ["acpi.hid": .string("ACPI0001"), "acpi.cid": .string("PNP0D10")],
      ["acpi.hid": .string("PNP0303")], [:],
    ]
    var accepted = 0
    for properties in cases {
      let matched = entry.matchDictionaries.contains { $0.matches(properties) }
      let taken: Bool
      if case .accept = await driver.probe(node: node(properties)) { taken = true } else { taken = false }
      XCTAssertEqual(matched, taken, "\(properties)")
      if taken { accepted += 1 }
    }
    XCTAssertEqual(accepted, 4)
  }

  /// Benchmark: an interrupt costs the same however many have been handled.
  /// Prints the cost of a key press through the driver, and checks that
  /// late keys cost what early ones did and that no memory accumulates.
  func testInterruptCostStaysFlat() async throws {
    let bench = try Bench(["usb-kbd,bus=xhci.0,port=1", "usb-mouse,bus=xhci.0,port=2"])
    defer { bench.machine.stop() }
    try await bench.start()
    let clock = ContinuousClock()
    func batch(_ count: Int) throws -> (accesses: UInt64, time: Duration) {
      let before = bench.machine.exchanges
      var spent = Duration.zero
      for round in 0..<count {
        try bench.machine.key("a", down: round % 2 == 0)
        bench.machine.wait(microseconds: 20_000)
        spent += clock.measure { bench.driver.interruptDelivered() }
        _ = bench.environment.events()
      }
      return (bench.machine.exchanges - before, spent)
    }
    _ = try batch(40)
    let live = bench.machine.live.count
    let completions = bench.environment.line.completions
    let early = try batch(200)
    _ = try batch(1000)
    let late = try batch(200)
    XCTAssertEqual(bench.environment.line.completions, completions + 1400)
    XCTAssertEqual(bench.machine.live.count, live)
    print(
      "a key through the xHCI driver: \(late.accesses / 200) machine accesses,",
      "\(late.time / 200) each (\(early.time / 200) early) over 1400 interrupts")
    XCTAssertLessThanOrEqual(late.accesses * 10, early.accesses * 11)
  }
}

/// Registers of nothing, for a driver that is never started.
private struct Blank: MmioRegisterBackend {
  var byteCount: UInt64 { 0 }
  func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering)
    -> Result<UInt64, DriverError>
  { .failure(.deviceRemoved) }
  func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
    -> Result<Void, DriverError>
  { .failure(.deviceRemoved) }
}
