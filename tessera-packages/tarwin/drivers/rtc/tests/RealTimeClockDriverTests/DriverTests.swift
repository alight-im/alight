import Foundation
import RealTimeClockDriver
import Synchronization
import TarwinDeviceKit
import XCTest

/// The driver as DeviceKit runs it: started through a `DriverContext`, on
/// QEMU's clock models, with the manager's side recorded.
final class DriverTests: XCTestCase {
  private let start: Int64 = 1_904_281_689
  private let rtcArguments = ["-rtc", "base=2030-05-06T07:08:09,clock=vm"]

  /// The kernel's side of one interrupt: masked from delivery to completion.
  final class Line: InterruptSourceBackend, @unchecked Sendable {
    var bound: (port: UInt64, key: UInt64)?
    var completions = 0
    func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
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

  struct Slot: ClockSlot {
    var registers: (any MmioRegisterBackend)?
    var ports: ClockPortBlock?
    var line: Line?
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      registers.map { .success($0) } ?? .failure(.invalidRequest("slot has no register range"))
    }
    func ports(_ slot: DeviceSlotHandle) -> Result<ClockPortBlock, DriverError> {
      ports.map { .success($0) } ?? .failure(.invalidRequest("slot has no port block"))
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
      .success(line.map { InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: $0) })
    }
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
    var refuseRegistration = false
    var endpoint: RealTimeClockEndpoint?
    var registered: (family: String, node: NodeHandle)?
    var properties = [String: PropertyValue]()

    init(properties: [String: PropertyValue]) {
      info = NodeInfo(
        id: 9, stableID: StableNodeID(high: 1, low: 2), name: "rtc", provider: 1, families: [],
        properties: properties, state: .starting, powerState: .on, driver: nil)
    }
    func node() -> NodeInfo { info }
    func slot() -> DeviceSlotHandle? { hasSlot ? DeviceSlotHandle(rawValue: 3) : nil }
    func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
    func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
      .failure(.firmwareMissing(name))
    }
    func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
      .failure(.invalidRequest("a clock publishes nothing"))
    }
    func unpublish(child: NodeHandle) {}
    func setProperty(key: String, value: PropertyValue) { properties[key] = value }
    func register(
      family: String, node: NodeHandle, implementation: any Sendable
    ) -> Result<FamilyEndpoint, DriverError> {
      if refuseRegistration { return .failure(.invalidRequest("refused")) }
      registered = (family, node)
      endpoint = implementation as? RealTimeClockEndpoint
      return .success(FamilyEndpoint(rawValue: 6)!)
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      .failure(.invalidRequest("a clock uses no family"))
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { Silent() }
    func log() -> any DriverLog { Silent() }
  }

  private struct Bench {
    let machine: QEMUMachine
    let line: Line
    let manager: Manager
    let driver: RealTimeClockDeviceDriver
    /// Whether the device holds its interrupt line up.
    let asserted: () throws -> Bool

    /// What the kernel does: one notification while the line is up and the
    /// interrupt is not masked by an earlier, uncompleted delivery.
    func deliver() throws {
      if try asserted() { driver.interruptDelivered() }
    }
    func endpoint() throws -> RealTimeClockEndpoint { try XCTUnwrap(manager.endpoint) }
  }

  private func pl031(interrupt: Bool = true) throws -> Bench {
    let binary = try QEMUMachine.locate("qemu-system-aarch64", variable: "TARWIN_QEMU_AARCH64")
    let machine = try QEMUMachine(
      binary: binary, arguments: ["-machine", "virt,accel=qtest", "-cpu", "cortex-a57"] + rtcArguments)
    let line = Line()
    let slot = Slot(
      registers: QEMURegisters(machine: machine, base: 0x0901_0000, byteCount: 0x1000),
      line: interrupt ? line : nil)
    return Bench(
      machine: machine, line: line,
      manager: Manager(properties: [
        "dt.compatible": .array([.string("arm,pl031"), .string("arm,primecell")])
      ]),
      driver: RealTimeClockDeviceDriver(slot: slot, port: 70, key: 71),
      asserted: { try machine.number("readl \(0x0901_0018)") & 1 != 0 })
  }
  private func cmos() throws -> Bench {
    let binary = try QEMUMachine.locate("qemu-system-x86_64", variable: "TARWIN_QEMU_X64")
    let machine = try QEMUMachine(
      binary: binary, arguments: ["-machine", "pc,accel=qtest"] + rtcArguments)
    let line = Line()
    let slot = Slot(
      ports: ClockPortBlock(
        ports: QEMUPorts(machine: machine), indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32),
      line: line)
    return Bench(
      machine: machine, line: line,
      manager: Manager(properties: ["acpi.hid": .string("PNP0B00")]),
      driver: RealTimeClockDeviceDriver(slot: slot, port: 70, key: 71),
      // Register C would be cleared by reading it; the interrupt request
      // flag is visible in the alarm flag the driver itself consumes, so the
      // kernel's notification is modelled as always possible.
      asserted: { true })
  }
  private func started(_ bench: Bench) async throws {
    let context = DriverContext(backend: bench.manager)
    guard case .accept = await bench.driver.probe(node: bench.manager.info) else {
      return XCTFail("the driver declined its own node")
    }
    try await bench.driver.start(context: context, restart: nil).get()
  }

  func testStartRegistersTheFamilyOnItsNodeAndServesTheTimeService() async throws {
    let bench = try pl031()
    defer { bench.machine.stop() }
    try await started(bench)
    XCTAssertEqual(bench.manager.registered?.family, "RealTimeClock")
    XCTAssertEqual(bench.manager.registered?.node, NodeHandle(rawValue: bench.manager.info.id))
    XCTAssertEqual(bench.manager.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(bench.line.bound?.port, 70)
    XCTAssertEqual(bench.line.bound?.key, 71)

    let clock = try bench.endpoint()
    XCTAssertEqual(try clock.now().get().seconds, start)
    try clock.set(XCTUnwrap(WallClockTime(seconds: start + 1000))).get()
    try bench.machine.advance(seconds: 5)
    XCTAssertEqual(try clock.now().get().seconds, start + 1005)
  }

  func testAnAlarmReachesTheTimeServiceOnceAndTheInterruptIsCompletedAfterIt() async throws {
    let bench = try pl031()
    defer { bench.machine.stop() }
    try await started(bench)
    let clock = try bench.endpoint()
    let calls = Mutex(0)
    let line = bench.line
    let completedBeforeHandler = Mutex<Int?>(nil)
    clock.setAlarmHandler {
      calls.withLock { $0 += 1 }
      completedBeforeHandler.withLock { $0 = line.completions }
    }
    try clock.setAlarm(atSeconds: start + 10).get()
    try bench.machine.advance(seconds: 9)
    try bench.deliver()
    XCTAssertEqual(calls.withLock { $0 }, 0)
    try bench.machine.advance(seconds: 2)
    try bench.deliver()
    XCTAssertEqual(calls.withLock { $0 }, 1)
    XCTAssertEqual(clock.alarmsFired, 1)
    // The device was acknowledged and the handler ran before the kernel was
    // told to unmask; the line is down afterwards.
    XCTAssertEqual(completedBeforeHandler.withLock { $0 }, 0)
    XCTAssertEqual(bench.line.completions, 1)
    XCTAssertFalse(try bench.asserted())
    try bench.machine.advance(seconds: 60)
    try bench.deliver()
    XCTAssertEqual(calls.withLock { $0 }, 1)
  }

  func testASuspendedDriverRefusesTheServiceButItsAlarmStillWakes() async throws {
    let bench = try pl031()
    defer { bench.machine.stop() }
    try await started(bench)
    let clock = try bench.endpoint()
    try clock.setAlarm(atSeconds: start + 30).get()
    try await bench.driver.suspend(target: .off).get()
    guard case .failure(.invalidRequest) = clock.now() else {
      return XCTFail("a suspended driver answered")
    }
    guard case .failure(.invalidRequest) = clock.cancelAlarm() else {
      return XCTFail("a suspended driver changed the alarm")
    }
    try bench.machine.advance(seconds: 31)
    XCTAssertTrue(try bench.asserted())
    try bench.deliver()
    try await bench.driver.resume().get()
    XCTAssertEqual(clock.alarmsFired, 1)
    XCTAssertEqual(try clock.now().get().seconds, start + 31)
    // Suspend and resume are refused out of order.
    guard case .failure = await bench.driver.resume() else { return XCTFail("resumed twice") }
  }

  func testUnbindingDisarmsTheAlarmAndShutdownKeepsIt() async throws {
    for (reason, fires) in [(StopReason.unbind, false), (.shutdown, true), (.update, true)] {
      let bench = try pl031()
      defer { bench.machine.stop() }
      try await started(bench)
      let clock = try bench.endpoint()
      try clock.setAlarm(atSeconds: start + 5).get()
      try await bench.driver.stop(reason: reason).get()
      guard case .failure(.invalidRequest) = clock.now() else {
        return XCTFail("a stopped driver answered")
      }
      try bench.machine.advance(seconds: 10)
      XCTAssertEqual(try bench.asserted(), fires, "\(reason)")
      // A stopped driver takes no interrupt.
      bench.driver.interruptDelivered()
      XCTAssertEqual(clock.alarmsFired, 0)
      XCTAssertEqual(bench.line.completions, 0)
    }
  }

  func testARemovedDeviceIsNeverTouchedAgain() async throws {
    let bench = try pl031()
    try await started(bench)
    let clock = try bench.endpoint()
    try clock.setAlarm(atSeconds: start + 5).get()
    // The machine is gone before the driver hears of it.
    bench.machine.stop()
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(clock.now(), .failure(.deviceRemoved))
    guard case .failure(.deviceRemoved) = clock.setAlarm(atSeconds: start + 50) else {
      return XCTFail("a removed device armed an alarm")
    }
  }

  func testPreparingForRemovalDisarmsAndClosesTheService() async throws {
    let bench = try pl031()
    defer { bench.machine.stop() }
    try await started(bench)
    let clock = try bench.endpoint()
    try clock.setAlarm(atSeconds: start + 5).get()
    try await bench.driver.prepareForRemoval().get()
    guard case .failure(.invalidRequest) = clock.setAlarm(atSeconds: start + 7) else {
      return XCTFail("a leaving driver armed an alarm")
    }
    try bench.machine.advance(seconds: 10)
    XCTAssertFalse(try bench.asserted())
    try await bench.driver.stop(reason: .removed).get()
  }

  func testAClockWithoutAnInterruptKeepsTimeButOffersNoWake() async throws {
    let bench = try pl031(interrupt: false)
    defer { bench.machine.stop() }
    try await started(bench)
    XCTAssertEqual(bench.manager.properties["power.wakeCapable"], .bool(false))
    let clock = try bench.endpoint()
    XCTAssertEqual(try clock.now().get().seconds, start)
    guard case .failure(.unsupported) = clock.setAlarm(atSeconds: start + 5) else {
      return XCTFail("an alarm without an interrupt was armed")
    }
  }

  func testTheCMOSClockRunsThroughItsPortBlock() async throws {
    let bench = try cmos()
    defer { bench.machine.stop() }
    try await started(bench)
    let clock = try bench.endpoint()
    XCTAssertEqual(try clock.now().get().seconds, start)
    try clock.setAlarm(atSeconds: start + 20).get()
    try bench.machine.advance(seconds: 10)
    try bench.deliver()
    XCTAssertEqual(clock.alarmsFired, 0)
    XCTAssertEqual(bench.line.completions, 1)
    try bench.machine.advance(seconds: 11)
    try bench.deliver()
    XCTAssertEqual(clock.alarmsFired, 1)
    XCTAssertEqual(bench.line.completions, 2)
  }

  func testStartFailsClosed() async throws {
    // Hardware that does not identify as the clock firmware named.
    let wrong = try pl031()
    defer { wrong.machine.stop() }
    let elsewhere = RealTimeClockDeviceDriver(
      slot: Slot(
        registers: QEMURegisters(machine: wrong.machine, base: 0x0900_0000, byteCount: 0x1000)),
      port: 70, key: 71)
    let context = DriverContext(backend: wrong.manager)
    guard case .failure(.deviceNotResponding) = await elsewhere.start(context: context, restart: nil)
    else { return XCTFail("started on hardware that is not a PL031") }
    XCTAssertNil(wrong.manager.registered)

    // No slot, the wrong kind of resource, a refused registration.
    wrong.manager.hasSlot = false
    guard case .failure(.invalidRequest) = await wrong.driver.start(context: context, restart: nil)
    else { return XCTFail("started without a slot") }
    wrong.manager.hasSlot = true
    let portsOnly = RealTimeClockDeviceDriver(slot: Slot(), port: 70, key: 71)
    guard case .failure = await portsOnly.start(context: context, restart: nil) else {
      return XCTFail("started without registers")
    }
    wrong.manager.refuseRegistration = true
    guard case .failure = await wrong.driver.start(context: context, restart: nil) else {
      return XCTFail("started without its family")
    }
    XCTAssertEqual(wrong.driver.diagnostics(topic: "state"), "")
    // The same driver starts once the manager accepts it, and only once.
    wrong.manager.refuseRegistration = false
    try await wrong.driver.start(context: context, restart: nil).get()
    guard case .failure(.invalidRequest) = await wrong.driver.start(context: context, restart: nil)
    else { return XCTFail("started twice") }
    XCTAssertNotEqual(wrong.driver.diagnostics(topic: "state"), "")
    XCTAssertEqual(wrong.driver.diagnostics(topic: "no such topic"), "")
  }

  func testProbeAndManifestAgreeOnWhichNodesAreClocks() async throws {
    let driver = RealTimeClockDeviceDriver(slot: Slot(), port: 1, key: 1)
    let entry = RealTimeClockDeviceDriver.manifestEntry
    let package = DriverPackageManifest(
      isDriverKind: true, modulesAreDriverProfile: true, hasSourceReproducibilityRecord: true,
      deviceKit: DriverAPICatalog.firstVersion, license: "GPL-3.0-or-later", drivers: [entry])
    XCTAssertEqual(validateDriverPackage(package), [])

    let nodes: [([String: PropertyValue], Bool)] = [
      (["dt.compatible": .string("arm,pl031")], true),
      (["dt.compatible": .string("google,goldfish-rtc")], true),
      (["acpi.hid": .string("PNP0B00")], true),
      (["acpi.hid": .string("ACPI0000"), "acpi.cid": .string("PNP0B00")], true),
      (["dt.compatible": .string("arm,pl011")], false),
      (["acpi.hid": .string("PNP0303")], false),
      ([:], false),
    ]
    for (properties, clock) in nodes {
      let info = NodeInfo(
        id: 2, stableID: StableNodeID(high: 0, low: 1), name: "n", provider: 1, families: [],
        properties: properties, state: .matching, powerState: .on, driver: nil)
      var accepted = false
      if case .accept = await driver.probe(node: info) { accepted = true }
      XCTAssertEqual(accepted, clock, "\(properties)")
      XCTAssertEqual(entry.matchDictionaries.contains { $0.matches(properties) }, clock)
    }
  }

  /// A port block that counts what the driver does to it.
  final class CountedPorts: PortIoBackend, @unchecked Sendable {
    let chip = FaultTests.Chip()
    var accesses = 0
    func load8(port: UInt16) -> Result<UInt8, DriverError> {
      accesses += 1
      return chip.load8(port: port)
    }
    func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
      accesses += 1
      return chip.store8(port: port, value: value)
    }
  }

  /// Benchmark: a time read and an interrupt delivery through the driver
  /// cost the same device accesses after thousands of them as at the start.
  func testServiceCostStaysFlat() async throws {
    let ports = CountedPorts()
    let line = Line()
    let manager = Manager(properties: ["acpi.hid": .string("PNP0B00")])
    let driver = RealTimeClockDeviceDriver(
      slot: Slot(
        ports: ClockPortBlock(ports: ports, indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32),
        line: line),
      port: 70, key: 71)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let clock = try XCTUnwrap(manager.endpoint)
    var costs = [Int]()
    let rounds = 8000
    let began = ContinuousClock.now
    for round in 0..<rounds {
      let before = ports.accesses
      _ = try clock.now().get()
      driver.interruptDelivered()
      costs.append(ports.accesses - before)
      XCTAssertEqual(line.completions, round + 1)
    }
    let elapsed = ContinuousClock.now - began
    let early = costs[..<1000].reduce(0, +), late = costs[(rounds - 1000)...].reduce(0, +)
    print(
      "a time read and an interrupt: \(late / 1000) port accesses, "
        + "\(elapsed / rounds) each over \(rounds) rounds")
    XCTAssertLessThanOrEqual(late * 10, early * 11)
  }
}
