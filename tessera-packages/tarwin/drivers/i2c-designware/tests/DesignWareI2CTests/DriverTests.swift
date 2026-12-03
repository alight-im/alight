import DesignWareI2C
import DesignWareI2CSimulation
import HIDInput
import I2CBus
import I2CHID
import I2CHIDSimulation
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// The driver as DeviceKit runs it: started through a `DriverContext`
/// against the model, with the manager's and the kernel's sides recorded.
final class DriverTests: XCTestCase {
  /// The kernel's side of the controller's interrupt: masked from delivery
  /// to completion.
  final class Line: InterruptSourceBackend, @unchecked Sendable {
    var bound: (port: UInt64, key: UInt64)?
    var masked = false
    var completions = 0
    func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
      bound = (port, key)
      return .success(())
    }
    func complete() -> Result<Void, DriverError> {
      completions += 1
      masked = false
      return .success(())
    }
    func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
      .success(())
    }
  }

  final class Environment: DesignWareI2CEnvironment, @unchecked Sendable {
    let model: SimulatedDesignWareI2C
    let line = Line()
    var hasInterrupt = true
    var given = DesignWareI2CTiming(inputClockHertz: 100_000_000)
    var deliveries = 0
    /// The model's line was up when the driver was bound to it.
    var assertedAtBind = false

    init(model: SimulatedDesignWareI2C) { self.model = model }
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .success(model)
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
      .success(
        hasInterrupt
          ? InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: line) : nil)
    }
    func timing(_ slot: DeviceSlotHandle) -> Result<DesignWareI2CTiming, DriverError> {
      .success(given)
    }
    func awaitInterrupt(microseconds: UInt32) -> Bool {
      var left = UInt64(microseconds) * 1000
      while line.masked || !model.interruptAsserted {
        guard left > 0 else { return false }
        let step = min(left, 2000)
        model.advance(nanoseconds: step)
        left -= step
      }
      line.masked = true
      deliveries += 1
      return true
    }
    func pause(microseconds: UInt32) { model.advance(nanoseconds: UInt64(microseconds) * 1000) }
    func monotonicNanoseconds() -> UInt64 { model.nanoseconds }
  }

  final class Log: PowerControl, DriverLog, @unchecked Sendable {
    var lines: [String] = []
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
    func write(level: DeviceKitLogLevel, category: String, message: String) {
      lines.append(message)
    }
  }

  /// The manager's side of the bootstrap channel for the controller's node.
  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let journal = Log()
    var hasSlot = true
    var refuseRegistration = false
    var properties = [String: PropertyValue]()
    var registered: (family: String, node: NodeHandle, bus: any I2CController)?

    init(properties: [String: PropertyValue]) {
      info = NodeInfo(
        id: 4, stableID: StableNodeID(high: 1, low: 2), name: "i2c0", provider: 1,
        families: [], properties: properties, state: .starting, powerState: .on, driver: nil)
    }
    func node() -> NodeInfo { info }
    func slot() -> DeviceSlotHandle? { hasSlot ? DeviceSlotHandle(rawValue: 3) : nil }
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
        let bus = implementation as? any I2CController
      else { return .failure(.invalidRequest("not the controller's node")) }
      registered = (family, node, bus)
      return .success(FamilyEndpoint(rawValue: node.rawValue)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      .failure(.unsupported("the controller uses no family"))
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { journal }
    func log() -> any DriverLog { journal }
  }

  private struct Bench {
    let model: SimulatedDesignWareI2C
    let memory = SimulatedI2CMemory()
    let environment: Environment
    let manager: Manager
    let driver: DesignWareI2CDriver
    let target = I2CTarget(address: 0x2c, hertz: 400_000)!

    init(
      properties: [String: PropertyValue] = ["acpi.hid": .string("AMDI0010")],
      _ change: (inout SimulatedDesignWareI2CConfiguration) -> Void = { _ in }
    ) {
      var configuration = SimulatedDesignWareI2CConfiguration()
      change(&configuration)
      model = SimulatedDesignWareI2C(configuration)
      model.attach(memory, address: 0x2c, hertz: 400_000)
      environment = Environment(model: model)
      manager = Manager(properties: properties)
      driver = DesignWareI2CDriver(environment: environment, port: 70, key: 71)
    }
    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var bus: any I2CController {
      get throws { try XCTUnwrap(manager.registered?.bus) }
    }
    func exchange() throws -> Result<[UInt8], DriverError> {
      try bus.transfer(to: target, write: [3], readLength: 4)
    }
  }

  func testProbeAcceptsTheControllerUnderEveryNameItGoesBy() async {
    let driver = Bench().driver
    func probe(_ properties: [String: PropertyValue]) async -> ProbeResult {
      await driver.probe(
        node: NodeInfo(
          id: 4, stableID: StableNodeID(high: 1, low: 2), name: "i2c0", provider: 1,
          families: [], properties: properties, state: .starting, powerState: .on, driver: nil))
    }
    let accepted: [[String: PropertyValue]] = [
      ["acpi.hid": .string("INT33C3")],
      ["acpi.hid": .string("VEND0001"), "acpi.cid": .string("AMDI0010")],
      ["acpi.hid": .string("VEND0001"), "acpi.cid": .array([.string("X"), .string("80860F41")])],
      ["dt.compatible": .string("snps,designware-i2c")],
      ["dt.compatible": .array([.string("vendor,soc-i2c"), .string("snps,designware-i2c")])],
      ["pci.vendor": .u64(0x8086), "pci.device": .u64(0x9d60)],
    ]
    for properties in accepted {
      guard case .accept = await probe(properties) else {
        return XCTFail("\(properties) was declined")
      }
    }
    let declined: [[String: PropertyValue]] = [
      [:], ["acpi.hid": .string("PNP0C50")], ["dt.compatible": .string("snps,dw-apb-uart")],
      ["pci.vendor": .u64(0x1022), "pci.device": .u64(0x9d60)],
      ["pci.vendor": .u64(0x8086), "pci.device": .u64(0x1234)],
    ]
    for properties in declined {
      guard case .decline = await probe(properties) else {
        return XCTFail("\(properties) was accepted")
      }
    }
  }

  func testManifestMatchesWhatProbeAccepts() {
    let entry = DesignWareI2CDriver.manifestEntry
    XCTAssertEqual(entry.familiesOffered, [I2CFamily.familyName])
    XCTAssertFalse(entry.matchDictionaries.isEmpty)
  }

  func testStartRegistersABusThatCarriesTransactions() async throws {
    let bench = Bench()
    try await bench.start().get()
    XCTAssertEqual(bench.manager.registered?.family, I2CFamily.familyName)
    XCTAssertEqual(bench.manager.registered?.node.rawValue, 4)
    XCTAssertEqual(bench.environment.line.bound?.port, 70)
    XCTAssertEqual(bench.environment.line.bound?.key, 71)
    XCTAssertNotNil(bench.manager.properties["i2c.hertz"])
    let answer = try bench.exchange().get()
    XCTAssertEqual(bench.memory.events, expectedEvents(write: [3], read: answer))
    // Interrupt-driven, with every delivery completed.
    XCTAssertGreaterThan(bench.environment.deliveries, 0)
    XCTAssertEqual(bench.environment.line.completions, bench.environment.deliveries)
    XCTAssertFalse(bench.environment.line.masked)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertFalse(bench.driver.diagnostics(topic: "state").isEmpty)
    XCTAssertEqual(bench.driver.diagnostics(topic: "nothing"), "")
  }

  func testDeviceDriverSeesOnlyItsOwnDevice() async throws {
    let bench = Bench()
    try await bench.start().get()
    let other = SimulatedI2CMemory()
    bench.model.attach(other, address: 0x2d, hertz: 400_000)
    let endpoint: any I2CDeviceEndpoint = I2CScopedDevice(
      controller: try bench.bus, target: bench.target)
    XCTAssertEqual(try endpoint.transfer(write: [9, 1, 2], readLength: 0).get(), [])
    XCTAssertEqual(try endpoint.transfer(write: [9], readLength: 2).get(), [1, 2])
    XCTAssertEqual(other.events, [])
  }

  func testControllerWithoutAnInterruptPolls() async throws {
    let bench = Bench()
    bench.environment.hasInterrupt = false
    try await bench.start().get()
    XCTAssertNil(bench.environment.line.bound)
    XCTAssertEqual(try bench.exchange().get().count, 4)
    XCTAssertEqual(bench.environment.deliveries, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testIntelFunctionComesUpWithTheChipsClock() async throws {
    let bench = Bench(properties: ["pci.vendor": .u64(0x8086), "pci.device": .u64(0xa368)]) {
      $0.lpssWrapper = true
      $0.inputClockHertz = 216_000_000
    }
    // Firmware says nothing of the clock; the chip fixes it.
    bench.environment.given = DesignWareI2CTiming()
    try await bench.start().get()
    XCTAssertEqual(try bench.exchange().get().count, 4)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertLessThanOrEqual(bench.model.clockHertz, 400_000)
  }

  func testStartFailsClosed() async throws {
    let wrongNode = Bench(properties: ["acpi.hid": .string("PNP0C50")])
    guard case .failure(.unsupported) = await wrongNode.start() else {
      return XCTFail("a node of another kind was started")
    }
    let noSlot = Bench()
    noSlot.manager.hasSlot = false
    guard case .failure(.invalidRequest) = await noSlot.start() else {
      return XCTFail("started without a slot")
    }
    let noTiming = Bench()
    noTiming.environment.given = DesignWareI2CTiming()
    guard case .failure(.unsupported) = await noTiming.start() else {
      return XCTFail("started without timing")
    }
    XCTAssertNil(noTiming.environment.line.bound)
    XCTAssertNil(noTiming.manager.registered)
    let gone = Bench()
    gone.model.remove()
    guard case .failure(.deviceRemoved) = await gone.start() else {
      return XCTFail("started on a controller that is gone")
    }
    let refused = Bench()
    refused.manager.refuseRegistration = true
    guard case .failure = await refused.start() else {
      return XCTFail("started without its family registered")
    }
    XCTAssertFalse(refused.model.interruptAsserted)
    let twice = Bench()
    try await twice.start().get()
    guard case .failure(.invalidRequest) = await twice.start() else {
      return XCTFail("started twice")
    }
  }

  func testInterruptOutsideATransactionIsQuietedAndCompleted() async throws {
    let bench = Bench()
    try await bench.start().get()
    _ = try bench.exchange().get()
    let before = bench.environment.line.completions
    bench.environment.line.masked = true
    bench.driver.interruptDelivered()
    XCTAssertEqual(bench.environment.line.completions, before + 1)
    XCTAssertFalse(bench.model.interruptAsserted)
    XCTAssertEqual(try bench.exchange().get().count, 4)
  }

  func testSuspendRefusesTransactionsAndResumeSurvivesPowerLoss() async throws {
    let bench = Bench()
    try await bench.start().get()
    _ = try bench.exchange().get()
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .on) else {
      return XCTFail("on was taken for a suspended state")
    }
    try await bench.driver.suspend(target: .off).get()
    XCTAssertFalse(bench.model.enabled)
    let wire = bench.model.bytesOnWire
    guard case .failure(.invalidRequest) = try bench.exchange() else {
      return XCTFail("a suspended controller carried a transaction")
    }
    XCTAssertEqual(bench.model.bytesOnWire, wire)
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .off) else {
      return XCTFail("suspended twice")
    }
    bench.model.powerCycle()
    try await bench.driver.resume().get()
    bench.memory.forgetEvents()
    let answer = try bench.exchange().get()
    XCTAssertEqual(bench.memory.events, expectedEvents(write: [3], read: answer))
    guard case .failure(.invalidRequest) = await bench.driver.resume() else {
      return XCTFail("resumed while running")
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStopLeavesTheControllerOffAndTheBusGone() async throws {
    for reason in [StopReason.unbind, .update, .shutdown, .restartRequested] {
      let bench = Bench()
      try await bench.start().get()
      _ = try bench.exchange().get()
      let bus = try bench.bus
      try await bench.driver.stop(reason: reason).get()
      XCTAssertFalse(bench.model.enabled)
      XCTAssertFalse(bench.model.interruptAsserted)
      XCTAssertEqual(
        bus.transfer(to: bench.target, write: [1], readLength: 1), .failure(.deviceRemoved))
      try await bench.driver.stop(reason: reason).get()
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testRemovalIsReportedAndStopDoesNotTouchTheController() async throws {
    let bench = Bench()
    try await bench.start().get()
    bench.model.remove()
    XCTAssertEqual(try bench.exchange(), .failure(.deviceRemoved))
    let accesses = bench.model.accesses
    XCTAssertEqual(try bench.exchange(), .failure(.deviceRemoved))
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(bench.model.accesses, accesses)
  }

  func testPrepareForRemovalQuiescesAndEndsTheBus() async throws {
    let bench = Bench()
    try await bench.start().get()
    try await bench.driver.prepareForRemoval().get()
    XCTAssertFalse(bench.model.enabled)
    XCTAssertEqual(try bench.exchange(), .failure(.deviceRemoved))
    try await bench.driver.stop(reason: .removed).get()
  }

  func testLifecycleCallsBeforeStartAreRefused() async {
    let bench = Bench()
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .off),
      case .failure(.invalidRequest) = await bench.driver.resume(),
      case .failure(.invalidRequest) = await bench.driver.prepareForRemoval(),
      case .success = await bench.driver.stop(reason: .unbind)
    else { return XCTFail("a driver that never started did something") }
    bench.driver.interruptDelivered()
    XCTAssertEqual(bench.model.accesses, 0)
  }

  // MARK: With the I2C HID class driver on the bus

  struct HIDWire: I2CHIDBringUp {
    let device: SimulatedI2CHIDDevice
    func awaitInterrupt(milliseconds: UInt32) -> Bool {
      var left = milliseconds
      while !device.interruptAsserted {
        guard left > 0 else { return false }
        device.advance(milliseconds: 1)
        left -= 1
      }
      return true
    }
    func interruptHandled() {}
    func nanoseconds() -> UInt64 { device.milliseconds * 1_000_000 }
  }

  final class Ring: @unchecked Sendable {
    let raw: UnsafeMutableRawPointer
    let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
    let count: UInt32 = 64
    var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }
    var consumer: RingEndpoint?
    var reader = InputReportReader(stride: 64)
    init() {
      let bytes = Int(RingFormat.records) + 2 * Int(count) * 64
      raw = .allocate(byteCount: bytes, alignment: 4096)
      cells = .init(
        start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
      for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
      cells[0].store(RingFormat.magic, ordering: .relaxed)
      cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
      cells[2].store(count, ordering: .relaxed)
      cells[3].store(64, ordering: .relaxed)
      consumer = RingEndpoint(fresh: view, completion: false, producer: false)
    }
    deinit {
      cells.deinitialize()
      raw.deallocate()
    }
    func writer() -> InputReportWriter {
      InputReportWriter(
        ring: RingEndpoint(fresh: view, completion: false, producer: true)!, count: count,
        stride: 64, device: 0)
    }
    func events() -> [InputEvent] {
      var seen: [InputEvent] = []
      var record = RingRecord()
      while case .transferred? = consumer?.pop(into: &record) {
        if let event = reader.accept(record) { seen.append(event) }
      }
      return seen
    }
  }

  /// HID 1.11 Appendix E.6: a keyboard without report IDs.
  static let keyboard: [UInt8] = [
    0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25,
    0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x95, 0x01, 0x75, 0x08, 0x81, 0x01, 0x95, 0x05,
    0x75, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x91, 0x02, 0x95, 0x01, 0x75, 0x03, 0x91,
    0x01, 0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x25, 0x65, 0x05, 0x07, 0x19, 0x00, 0x29, 0x65,
    0x81, 0x00, 0xc0,
  ]

  func testHIDDeviceWorksThroughTheController() async throws {
    for depth in [4, 64] {
      let bench = Bench {
        $0.transmitDepth = depth
        $0.receiveDepth = depth
      }
      try await bench.start().get()
      var configuration = SimulatedI2CHIDConfiguration(
        reportDescriptor: Self.keyboard, maxInputLength: 10, maxOutputLength: 3)
      configuration.defaults = [
        SimulatedI2CHIDConfiguration.key(type: 1, reportID: 0): [UInt8](repeating: 0, count: 8)
      ]
      let hid = SimulatedI2CHIDDevice(configuration)
      let wired = WiredHIDDevice(hid)
      bench.model.attach(wired, address: 0x15, hertz: 400_000)
      let endpoint = I2CScopedDevice(
        controller: try bench.bus, target: I2CTarget(address: 0x15, hertz: 400_000)!)
      let ring = Ring()
      var device = try I2CHIDDevice(
        bus: endpoint, descriptorRegister: 1, bringUp: HIDWire(device: hid),
        writer: ring.writer())

      // Keys go down and up; each report crosses the controller's FIFOs.
      let reports: [[UInt8]] = [
        [0, 0, 0x04, 0, 0, 0, 0, 0], [2, 0, 0x04, 0x05, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 0],
      ]
      var stamp: UInt64 = 1
      for report in reports {
        hid.input(report)
        while hid.interruptAsserted {
          _ = try device.interrupt(timestampNanoseconds: stamp).get()
          stamp += 1
        }
      }
      XCTAssertEqual(device.counters.delivered, UInt64(reports.count))
      XCTAssertEqual(ring.events().count, reports.count)

      // An output report (the LEDs) reaches the device.
      try device.send([0x03], kind: .output).get()
      XCTAssertEqual(hid.written.last?.bytes, [0x03])

      XCTAssertEqual(hid.findings, [])
      XCTAssertEqual(wired.disagreements, 0)
      XCTAssertEqual(bench.model.findings, [])

      // The device stops answering: the class driver sees the bus's error.
      hid.silence(true)
      XCTAssertEqual(
        endpoint.transfer(write: [1, 0], readLength: 2), .failure(.deviceNotResponding))
      hid.silence(false)
      XCTAssertEqual(try endpoint.transfer(write: [1, 0], readLength: 30).get().count, 30)
    }
  }
}
