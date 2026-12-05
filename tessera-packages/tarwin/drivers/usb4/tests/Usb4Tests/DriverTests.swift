import TarwinDeviceKit
import Usb4
import UsbHost
import XCTest
@testable import Usb4Simulation

/// The DeviceKit host driver against the register-level host-interface
/// simulation: start binds the slot's resources, the interrupt round advances
/// the fabric, and stop gives the hardware no DMA memory back.
final class Usb4DriverTests: XCTestCase {
  final class Backend: MmioRegisterBackend, @unchecked Sendable {
    let nhi: SimulatedNhi
    init(_ nhi: SimulatedNhi) { self.nhi = nhi }
    var byteCount: UInt64 { UInt64(nhi.registers.count) }
    func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering) -> Result<UInt64, DriverError> {
      guard width == .u32 else { return .failure(.invalidRequest("width")) }
      return .success(UInt64(nhi.read32(offset)))
    }
    func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering) -> Result<Void, DriverError> {
      guard width == .u32 else { return .failure(.invalidRequest("width")) }
      nhi.write32(offset, UInt32(value))
      return .success(())
    }
  }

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

  final class Environment: Usb4Environment, @unchecked Sendable {
    let nhi: SimulatedNhi
    let memory: SimulatedMemory
    let policy: TestPolicy
    let line = Line()
    var microseconds: UInt64 = 0
    init(nhi: SimulatedNhi, memory: SimulatedMemory, policy: TestPolicy) {
      self.nhi = nhi
      self.memory = memory
      self.policy = policy
    }
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .success(Backend(nhi))
    }
    func memory(_ slot: DeviceSlotHandle) -> Result<any UsbDmaMemory, DriverError> {
      .success(memory)
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource, DriverError> {
      .success(InterruptSource(interrupt: InterruptHandle(rawValue: 9)!, backend: line))
    }
    func delay() -> any UsbDelay { PumpDelay(nhi) }
    func monotonicMicroseconds() -> UInt64 { microseconds }
    func tunnelPolicy() -> any Usb4TunnelPolicy { policy }
  }

  final class Log: PowerControl, DriverLog, @unchecked Sendable {
    var lines: [String] = []
    func setPowerState(_ state: NodePowerState) -> Result<Void, DriverError> { .success(()) }
    func setClockEnabled(_ clock: String, _ enabled: Bool) -> Result<Void, DriverError> { .success(()) }
    func setClockRate(_ clock: String, hertz: UInt64) -> Result<Void, DriverError> { .success(()) }
    func setRegulatorEnabled(_ regulator: String, _ enabled: Bool) -> Result<Void, DriverError> { .success(()) }
    func setRegulatorVoltage(_ regulator: String, microvolts: UInt64) -> Result<Void, DriverError> { .success(()) }
    func setResetAsserted(_ reset: String, _ asserted: Bool) -> Result<Void, DriverError> { .success(()) }
    func write(level: DeviceKitLogLevel, category: String, message: String) {
      lines.append(message)
    }
  }

  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let journal = Log()
    var properties = [String: PropertyValue]()
    init(properties: [String: PropertyValue]) {
      info = NodeInfo(
        id: 6, stableID: StableNodeID(high: 1, low: 2), name: "usb4", provider: 1,
        families: [], properties: properties, state: .starting, powerState: .on, driver: nil)
    }
    func node() -> NodeInfo { info }
    func slot() -> DeviceSlotHandle? { DeviceSlotHandle(rawValue: 4) }
    func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 5)! }
    func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
      .failure(.firmwareMissing(name))
    }
    func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
      .failure(.invalidRequest("the driver publishes no children"))
    }
    func unpublish(child: NodeHandle) {}
    func setProperty(key: String, value: PropertyValue) { properties[key] = value }
    func register(family: String, node: NodeHandle, implementation: any Sendable) -> Result<FamilyEndpoint, DriverError> {
      .failure(.invalidRequest("the driver registers no family"))
    }
    func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
      .failure(.unsupported("the driver uses no family"))
    }
    func declareDependency(on: NodeHandle, kind: DependencyKind) {}
    func power() -> any PowerControl { journal }
    func log() -> any DriverLog { journal }
  }

  struct Bench {
    let memory = SimulatedMemory()
    let network = SimulatedNetwork()
    let nhi: SimulatedNhi
    let policy = TestPolicy()
    let environment: Environment
    let manager: Manager
    let driver: Usb4HostDriver

    init(properties: [String: PropertyValue] = ["pci.class": .u64(0x0c_03_40)]) {
      nhi = SimulatedNhi(memory: memory, network: network)
      environment = Environment(nhi: nhi, memory: memory, policy: policy)
      manager = Manager(properties: properties)
      driver = Usb4HostDriver(environment: environment, port: 70, key: 71)
    }

    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }

    /// A host router with a free lane port and the protocol adapters the
    /// tunnel tests need.
    func bareHost() {
      let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
      host.ports[1]?.type = .lane
      host.ports[2]?.type = .usb3Down
      host.ports[3]?.type = .pcieDown
      network.add(host)
    }

    /// A device router below the host's port 1, with both protocols upstream.
    @discardableResult
    func plugDevice() -> Usb4Route {
      let route = Usb4Route.host.down(1)
      let device = SimulatedRouter(route: route, portCount: 3, depth: 1, upstreamPort: 0)
      device.ports[1]?.type = .pcieUp
      device.ports[2]?.type = .usb3Up
      network.add(device)
      network.plug((.host, 1), (route, 0))
      return route
    }
  }

  func testProbeAcceptsOnlyTheUSB4PciClass() async {
    let bench = Bench()
    let accepted = await bench.driver.probe(node: bench.manager.info)
    XCTAssertEqual(accepted, .accept(0))
    let other = Bench(properties: ["pci.class": .u64(0x0c_03_30)])
    guard case .decline = await other.driver.probe(node: other.manager.info) else {
      return XCTFail("xHCI is not USB4")
    }
  }

  func testStartResetsBindsAndEnumeratesTheFabric() async throws {
    let bench = Bench()
    bench.bareHost()
    _ = bench.plugDevice()
    try await bench.start().get()
    XCTAssertEqual(bench.environment.line.bound?.port, 70)
    XCTAssertEqual(bench.environment.line.bound?.key, 71)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.reset) & Usb4Registers.hostRouterReset, 0)
    XCTAssertEqual(
      bench.nhi.read32(Usb4Registers.txOptionsBase) & (Usb4Registers.ringEnable | Usb4Registers.ringRaw),
      Usb4Registers.ringEnable | Usb4Registers.ringRaw)
    XCTAssertEqual(
      bench.nhi.read32(Usb4Registers.rxOptionsBase) & (Usb4Registers.ringEnable | Usb4Registers.ringRaw),
      Usb4Registers.ringEnable | Usb4Registers.ringRaw)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.rxOptionsBase + 4), 0xffff_ffff)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.ringInterruptBase), 1 | 1 << 12)
    XCTAssertEqual(try XCTUnwrap(bench.nhi.descriptorFields(tx: true, index: 0)) & (0x3 << 20), 0x3 << 20)
    // Receive frame slots the fabric did not need remain posted unchanged;
    // completed hardware writebacks do not retain the driver-owned flags.
    XCTAssertEqual(try XCTUnwrap(bench.nhi.descriptorFields(tx: false, index: 15)) & (0x3 << 20), 0x3 << 20)
    XCTAssertEqual(bench.manager.properties["power.wakeCapable"], .bool(true))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 2"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("usb3 tunnels 1"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pcie tunnels 1"))
  }

  func testAPlugEventOnTheInterruptRoundIsEnumeratedAndTunneled() async throws {
    let bench = Bench()
    bench.bareHost()
    try await bench.start().get()
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 1"))

    _ = bench.plugDevice()
    bench.nhi.service()
    bench.driver.interruptDelivered()

    XCTAssertEqual(bench.environment.line.completions, 1)
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 2"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("usb3 tunnels 1"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pcie tunnels 1"))
  }

  func testUnlockRetriesAPendingPCIeApproval() async throws {
    let bench = Bench()
    bench.bareHost()
    _ = bench.plugDevice()
    bench.policy.unlocked = false
    try await bench.start().get()
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pending approval 1"))
    XCTAssertTrue(bench.policy.asked.isEmpty, "a locked system is never even asked")

    bench.policy.unlocked = true
    bench.driver.systemUnlocked()

    XCTAssertFalse(bench.policy.asked.isEmpty)
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pcie tunnels 1"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pending approval 0"))
  }

  func testAPlugEventSeenDuringAConfigReadSurvivesForTheConnectionManager() throws {
    let bench = Bench()
    bench.bareHost()
    let channel = try XCTUnwrap(Usb4ControlChannel(registers: bench.nhi, memory: bench.memory))
    try channel.start()
    let route = bench.plugDevice()
    var now: UInt64 = 0
    guard case .success = channel.readConfig(
      route: .host, space: .router, offset: 0, length: 4, delay: PumpDelay(bench.nhi), now: &now)
    else { return XCTFail("the router read should answer") }

    let events = channel.service(now: now).plugEvents
    XCTAssertTrue(events.contains { $0.route == .host && $0.port == 1 && !$0.unplug })
    XCTAssertTrue(events.contains { $0.route == route && $0.port == 0 && !$0.unplug })
  }

  func testStandbyResumeServicesAccumulatedEvents() async throws {
    let bench = Bench()
    bench.bareHost()
    try await bench.start().get()
    try await bench.driver.suspend(target: .standby).get()

    _ = bench.plugDevice()
    bench.nhi.service()
    bench.driver.interruptDelivered()
    XCTAssertEqual(bench.environment.line.completions, 1)
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 1"))

    try await bench.driver.resume().get()
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 2"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pcie tunnels 1"))
  }

  func testPowerDownTunnelsAreTornDownBeforePowerLeavesAndRebuiltAtResume() async throws {
    let bench = Bench()
    bench.bareHost()
    let route = bench.plugDevice()
    try await bench.start().get()
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("usb3 tunnels 1"))
    let device = try XCTUnwrap(bench.network.routers[route.raw])
    XCTAssertNotEqual(try XCTUnwrap(device.ports[2]).space[0] & (1 << 31), 0)

    try await bench.driver.suspend(target: .off).get()
    // The teardown reached the live fabric before power left: both ends of
    // every tunnel are disabled and the rings are stopped.
    XCTAssertEqual(try XCTUnwrap(device.ports[2]).space[0] & (1 << 31), 0)
    XCTAssertEqual(try XCTUnwrap(device.ports[1]).space[0] & (1 << 31), 0)
    XCTAssertEqual(try XCTUnwrap(device.ports[1]).space[1], 0)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.txOptionsBase), 0)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.ringInterruptBase), 0)

    bench.nhi.powerCycle()
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.txRingBase), 0)
    // An interrupt round while powerless is completed without touching
    // hardware that is not there.
    let writesBefore = bench.nhi.writes
    bench.driver.interruptDelivered()
    XCTAssertEqual(bench.nhi.writes, writesBefore)

    try await bench.driver.resume().get()
    XCTAssertNotEqual(
      bench.nhi.read32(Usb4Registers.txOptionsBase) & Usb4Registers.ringEnable, 0)
    XCTAssertNotEqual(bench.nhi.read32(Usb4Registers.rxRingBase), 0)
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 2"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("usb3 tunnels 1"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pcie tunnels 1"))
    XCTAssertNotEqual(try XCTUnwrap(device.ports[2]).space[0] & (1 << 31), 0)
  }

  func testARouterGoneDuringPowerDownIsNotReprogrammedAtResume() async throws {
    let bench = Bench()
    bench.bareHost()
    let route = bench.plugDevice()
    try await bench.start().get()
    try await bench.driver.suspend(target: .off).get()
    bench.nhi.powerCycle()

    bench.network.unplug((.host, 1), (route, 0))
    bench.nhi.service()
    try await bench.driver.resume().get()

    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 1"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("usb3 tunnels 0"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pcie tunnels 0"))
  }

  func testARouterArrivingDuringPowerDownIsEnumeratedAndTunneledAtResume() async throws {
    let bench = Bench()
    bench.bareHost()
    try await bench.start().get()
    try await bench.driver.suspend(target: .off).get()
    bench.nhi.powerCycle()

    _ = bench.plugDevice()
    bench.nhi.service()
    try await bench.driver.resume().get()

    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("routers 2"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("usb3 tunnels 1"))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("pcie tunnels 1"))
  }

  func testStopDisablesTheControlRingsAndTheirInterrupts() async throws {
    let bench = Bench()
    bench.bareHost()
    try await bench.start().get()
    try await bench.driver.stop(reason: .shutdown).get()
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.txOptionsBase), 0)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.rxOptionsBase), 0)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.ringInterruptBase), 0)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.txRingBase), 0)
    XCTAssertEqual(bench.nhi.read32(Usb4Registers.rxRingBase), 0)
  }
}
