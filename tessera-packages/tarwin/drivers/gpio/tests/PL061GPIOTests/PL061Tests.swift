import GPIOBus
import PL061GPIO
import PL061Simulation
import Synchronization
import TarwinDeviceKit
import XCTest

/// The PL061 driver as DeviceKit runs it, against the register model, with
/// the manager's and the kernel's sides recorded.
final class PL061Tests: XCTestCase {
  /// The kernel's side of the controller's interrupt.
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

  final class Environment: PL061Environment, @unchecked Sendable {
    let model: any MmioRegisterBackend
    let line = Line()
    var hasInterrupt = true
    /// Notifications queued on ports, in order.
    var notified: [(port: UInt64, key: UInt64)] = []
    /// Ports whose owner is gone.
    var deadPorts: Set<UInt64> = []

    init(model: any MmioRegisterBackend) { self.model = model }
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .success(model)
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
      .success(
        hasInterrupt
          ? InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: line) : nil)
    }
    func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
      guard !deadPorts.contains(port) else { return .failure(.invalidRequest("no such port")) }
      notified.append((port, key))
      return .success(())
    }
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

  final class Manager: DriverContextBackend, @unchecked Sendable {
    let info: NodeInfo
    let journal = Log()
    var hasSlot = true
    var refuseRegistration = false
    var properties = [String: PropertyValue]()
    var registered: (family: String, node: NodeHandle, bus: any GPIOController)?

    init(properties: [String: PropertyValue]) {
      info = Self.node(properties)
    }
    static func node(_ properties: [String: PropertyValue]) -> NodeInfo {
      NodeInfo(
        id: 6, stableID: StableNodeID(high: 1, low: 2), name: "gpio0", provider: 1,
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
        let bus = implementation as? any GPIOController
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
    let model: SimulatedPL061
    let environment: Environment
    let manager: Manager
    let driver: PL061Driver

    init(
      model: SimulatedPL061 = SimulatedPL061(),
      properties: [String: PropertyValue] = ["dt.compatible": .string("arm,pl061")]
    ) {
      self.model = model
      environment = Environment(model: model)
      manager = Manager(properties: properties)
      driver = PL061Driver(environment: environment, port: 70, key: 71)
    }
    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    var bus: any GPIOController {
      get throws { try XCTUnwrap(manager.registered?.bus) }
    }
    func line(_ number: Int) throws -> GPIOScopedLine {
      GPIOScopedLine(controller: try bus, line: number)
    }
    /// What the kernel does while the controller holds its line up: one
    /// notification per unmasked assertion. Returns how many there were.
    @discardableResult func deliver() -> Int {
      var count = 0
      while model.interruptAsserted, count < 64 {
        let before = environment.line.completions
        driver.interruptDelivered()
        count += 1
        if environment.line.completions == before { break }
      }
      return count
    }
    /// A line's interrupt bound to `port` with the line number as its key.
    func watch(_ number: Int, _ trigger: GPIOTrigger, port: UInt64 = 90) throws -> InterruptSource {
      let source = InterruptSource(
        interrupt: InterruptHandle(rawValue: UInt64(number) + 100)!,
        backend: try line(number).interrupt(trigger: trigger).get())
      try source.bind(port: port, key: UInt64(number)).get()
      return source
    }
    var keys: [UInt64] { environment.notified.map(\.key) }
  }

  // MARK: Matching and starting

  func testProbeAcceptsThePL061UnderEveryNameItGoesBy() async {
    let driver = Bench().driver
    let accepted: [[String: PropertyValue]] = [
      ["dt.compatible": .string("arm,pl061")],
      ["dt.compatible": .array([.string("arm,pl061"), .string("arm,primecell")])],
      ["acpi.hid": .string("ARMH0061")],
      ["acpi.hid": .string("VEND0002"), "acpi.cid": .string("ARMH0061")],
    ]
    for properties in accepted {
      guard case .accept = await driver.probe(node: Manager.node(properties)) else {
        return XCTFail("\(properties) was declined")
      }
    }
    for properties: [String: PropertyValue] in [
      [:], ["dt.compatible": .string("arm,pl011")], ["acpi.hid": .string("ARMH0011")],
    ] {
      guard case .decline = await driver.probe(node: Manager.node(properties)) else {
        return XCTFail("\(properties) was accepted")
      }
    }
    XCTAssertEqual(PL061Driver.manifestEntry.familiesOffered, [GPIOFamily.familyName])
  }

  func testStartRegistersTheLinesAndLeavesFirmwaresOutputsAlone() async throws {
    let bench = Bench(model: SimulatedPL061(drivenByFirmware: 0b0000_1100, levels: 0b0000_0100))
    try await bench.start().get()
    XCTAssertEqual(bench.manager.registered?.family, GPIOFamily.familyName)
    XCTAssertEqual(bench.manager.registered?.node.rawValue, 6)
    XCTAssertEqual(bench.environment.line.bound?.port, 70)
    XCTAssertEqual(bench.environment.line.bound?.key, 71)
    XCTAssertEqual(try bench.bus.lineCount, 8)
    XCTAssertNotNil(bench.manager.properties["gpio.lines"])
    // What firmware drove is still driven, at the same level, without a glitch.
    XCTAssertTrue(bench.model.isOutput(line: 2))
    XCTAssertTrue(bench.model.level(line: 2))
    XCTAssertTrue(bench.model.isOutput(line: 3))
    XCTAssertFalse(bench.model.level(line: 3))
    XCTAssertEqual(bench.model.history(line: 2), [true])
    XCTAssertEqual(bench.model.history(line: 3), [false])
    // And the driver knows them as outputs.
    try bench.line(2).write(high: false).get()
    XCTAssertFalse(bench.model.level(line: 2))
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertFalse(bench.driver.diagnostics(topic: "state").isEmpty)
  }

  func testStartFailsClosed() async throws {
    let wrongNode = Bench(properties: ["dt.compatible": .string("arm,pl011")])
    guard case .failure(.unsupported) = await wrongNode.start() else {
      return XCTFail("a node of another kind was started")
    }
    let noSlot = Bench()
    noSlot.manager.hasSlot = false
    guard case .failure(.invalidRequest) = await noSlot.start() else {
      return XCTFail("started without a slot")
    }
    let gone = Bench()
    gone.model.remove()
    guard case .failure(.deviceRemoved) = await gone.start() else {
      return XCTFail("started on a controller that is gone")
    }
    XCTAssertNil(gone.environment.line.bound)
    let refused = Bench()
    refused.manager.refuseRegistration = true
    guard case .failure = await refused.start() else {
      return XCTFail("started without its family registered")
    }
    let twice = Bench()
    try await twice.start().get()
    guard case .failure(.invalidRequest) = await twice.start() else {
      return XCTFail("started twice")
    }
  }

  // MARK: Lines

  func testOutputsDriveAndInputsRead() async throws {
    let bench = Bench()
    try await bench.start().get()
    for number in 0..<8 {
      let line = try bench.line(number)
      // An input reads what the outside drives.
      bench.model.drive(line: number, high: true)
      XCTAssertTrue(try line.read().get())
      bench.model.drive(line: number, high: false)
      XCTAssertFalse(try line.read().get())
      guard case .failure(.invalidRequest) = line.write(high: true) else {
        return XCTFail("an input was written")
      }
      bench.model.drive(line: number, high: nil)
      try line.configure(.output(high: true)).get()
      XCTAssertTrue(bench.model.level(line: number))
      XCTAssertTrue(try line.read().get())
      try line.write(high: false).get()
      XCTAssertFalse(bench.model.level(line: number))
      try line.write(high: true).get()
      XCTAssertEqual(bench.model.history(line: number).suffix(3), [true, false, true])
      // Made an output again at the level it has, it does not move.
      try line.configure(.output(high: true)).get()
      XCTAssertEqual(bench.model.history(line: number).suffix(3), [true, false, true])
      // Other lines are untouched.
      for other in 0..<8 where other > number { XCTAssertFalse(bench.model.isOutput(line: other)) }
    }
    // Back to an input: the controller lets go.
    try bench.line(4).configure(.input).get()
    XCTAssertFalse(bench.model.isOutput(line: 4))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testLinesThatDoNotExistAreRefused() async throws {
    let bench = Bench()
    try await bench.start().get()
    let bus = try bench.bus
    for line in [-1, 8, 100] {
      guard case .failure(.invalidRequest) = bus.read(line: line),
        case .failure(.invalidRequest) = bus.write(line: line, high: true),
        case .failure(.invalidRequest) = bus.configure(line: line, .input),
        case .failure(.invalidRequest) = bus.interrupt(line: line, trigger: .risingEdge),
        case .failure(.invalidRequest) = bus.releaseInterrupt(line: line)
      else { return XCTFail("line \(line) was taken for one") }
    }
  }

  func testRandomOperationsAgreeWithTheWiring() async throws {
    let bench = Bench()
    try await bench.start().get()
    var random = Lehmer(state: 0x51ed_270b)
    var outputs = [Bool?](repeating: nil, count: 8)  // The level driven, for outputs.
    var outside = [Bool?](repeating: nil, count: 8)
    for _ in 0..<4000 {
      let number = Int.random(in: 0..<8, using: &random)
      let line = try bench.line(number)
      switch Int.random(in: 0..<5, using: &random) {
      case 0:
        let high = Bool.random(using: &random)
        if outside[number] == nil {
          try line.configure(.output(high: high)).get()
          outputs[number] = high
        }
      case 1:
        try line.configure(.input).get()
        outputs[number] = nil
      case 2:
        let high = Bool.random(using: &random)
        if outputs[number] == nil {
          guard case .failure(.invalidRequest) = line.write(high: high) else {
            return XCTFail("an input was written")
          }
        } else if outside[number] == nil || outside[number] == high {
          try line.write(high: high).get()
          outputs[number] = high
        }
      case 3:
        let high: Bool? = Bool.random(using: &random) ? Bool.random(using: &random) : nil
        if outputs[number] == nil || high == nil {
          bench.model.drive(line: number, high: high)
          outside[number] = high
        }
      default: break
      }
      for check in 0..<8 {
        let expected = outputs[check] ?? outside[check] ?? false
        XCTAssertEqual(try bench.line(check).read().get(), expected)
        XCTAssertEqual(bench.model.isOutput(line: check), outputs[check] != nil)
      }
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  // MARK: Interrupts

  /// Whether driving the line through `levels` (from low or high) meets the
  /// trigger at each step.
  func testEachTriggerNotifiesOnWhatItNamesAndNothingElse() async throws {
    let cases: [(GPIOTrigger, start: Bool, steps: [(Bool, Bool)])] = [
      (.risingEdge, false, [(true, true), (false, false), (true, true)]),
      (.fallingEdge, true, [(false, true), (true, false), (false, true)]),
      (.bothEdges, false, [(true, true), (false, true), (true, true)]),
    ]
    for (trigger, start, steps) in cases {
      let bench = Bench()
      try await bench.start().get()
      bench.model.drive(line: 3, high: start)
      let source = try bench.watch(3, trigger)
      bench.deliver()
      XCTAssertEqual(bench.keys, [], "\(trigger) fired on a line at rest")
      var expected = 0
      for (level, fires) in steps {
        bench.model.drive(line: 3, high: level)
        bench.deliver()
        if fires {
          expected += 1
          XCTAssertEqual(source.noteDelivery(), .pending)
          try source.complete().get()
          bench.deliver()
        }
        XCTAssertEqual(bench.keys.count, expected, "\(trigger) after going \(level)")
        XCTAssertFalse(bench.model.interruptAsserted)
      }
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testLevelNotifiesAgainForAsLongAsItHolds() async throws {
    for (trigger, active, latches) in [
      (GPIOTrigger.levelHigh, true, false), (.levelLow, false, false),
      (.levelHigh, true, true), (.levelLow, false, true),
    ] {
      let bench = Bench(model: SimulatedPL061(latchesLevels: latches))
      try await bench.start().get()
      bench.model.drive(line: 5, high: !active)
      let source = try bench.watch(5, trigger)
      bench.deliver()
      XCTAssertEqual(bench.keys, [])
      bench.model.drive(line: 5, high: active)
      for round in 1...3 {
        // One notification, and none more until the driver completes.
        XCTAssertEqual(bench.deliver(), 1)
        XCTAssertEqual(bench.keys.count, round)
        XCTAssertFalse(bench.model.interruptAsserted)
        XCTAssertEqual(source.noteDelivery(), .pending)
        try source.complete().get()
      }
      // The device was served: the level went away before the completion.
      bench.deliver()
      bench.model.drive(line: 5, high: !active)
      XCTAssertEqual(source.noteDelivery(), .pending)
      try source.complete().get()
      XCTAssertEqual(bench.deliver(), 0)
      XCTAssertEqual(bench.keys.count, 4)
    }
  }

  func testEdgeWhileMaskedIsNotLost() async throws {
    let bench = Bench()
    try await bench.start().get()
    let source = try bench.watch(1, .risingEdge)
    bench.model.drive(line: 1, high: true)
    bench.deliver()
    XCTAssertEqual(bench.keys, [1])
    // A second edge before the driver completes the first.
    bench.model.drive(line: 1, high: false)
    bench.model.drive(line: 1, high: true)
    XCTAssertEqual(bench.deliver(), 0)
    XCTAssertEqual(source.noteDelivery(), .pending)
    try source.complete().get()
    bench.deliver()
    XCTAssertEqual(bench.keys, [1, 1])
  }

  func testLinesInterruptIndependentlyAndTheControllerIsCompletedOncePerDelivery() async throws {
    let bench = Bench()
    try await bench.start().get()
    let sources = try (0..<8).map { try bench.watch($0, .risingEdge, port: 90 + UInt64($0)) }
    for number in [6, 0, 3] { bench.model.drive(line: number, high: true) }
    // Three lines at once are one delivery of the controller's interrupt.
    XCTAssertEqual(bench.deliver(), 1)
    XCTAssertEqual(bench.environment.line.completions, 1)
    XCTAssertEqual(Set(bench.keys), [0, 3, 6])
    XCTAssertEqual(
      Set(bench.environment.notified.map(\.port)), [90, 93, 96])
    // A masked line does not hold the others up.
    bench.model.drive(line: 7, high: true)
    bench.deliver()
    XCTAssertEqual(bench.keys.last, 7)
    for number in [0, 3, 6, 7] {
      XCTAssertEqual(sources[number].noteDelivery(), .pending)
      try sources[number].complete().get()
    }
    XCTAssertEqual(bench.deliver(), 0)
    XCTAssertEqual(bench.keys.count, 4)
  }

  func testInterruptIsOneClaimOnAnInputLine() async throws {
    let bench = Bench()
    try await bench.start().get()
    let line = try bench.line(2)
    let source = try bench.watch(2, .fallingEdge)
    guard case .failure(.invalidRequest) = line.interrupt(trigger: .risingEdge) else {
      return XCTFail("a line was given two interrupts")
    }
    guard case .failure(.invalidRequest) = line.configure(.output(high: true)) else {
      return XCTFail("a line with an interrupt became an output")
    }
    XCTAssertFalse(bench.model.isOutput(line: 2))
    guard case .failure(.invalidRequest) = source.complete() else {
      return XCTFail("completed with nothing delivered")
    }
    let output = try bench.line(4)
    try output.configure(.output(high: false)).get()
    guard case .failure(.invalidRequest) = output.interrupt(trigger: .risingEdge) else {
      return XCTFail("an output was given an interrupt")
    }
    let backend = try bench.line(3).interrupt(trigger: .levelHigh).get()
    guard case .failure(.unsupported) = backend.setModeration(
      .coalesce(intervalNanoseconds: 1000, maximumBurst: 4))
    else { return XCTFail("a line's interrupt was moderated") }
    try backend.setModeration(.disabled).get()
  }

  func testReleasedInterruptIsSilentAndItsOldOwnerPowerless() async throws {
    let bench = Bench()
    try await bench.start().get()
    let line = try bench.line(2)
    let old = try line.interrupt(trigger: .risingEdge).get()
    try old.bind(port: 90, key: 2).get()
    try line.releaseInterrupt().get()
    bench.model.drive(line: 2, high: true)
    XCTAssertEqual(bench.deliver(), 0)
    XCTAssertEqual(bench.keys, [])
    // The line can be claimed again, with another trigger; the edge from
    // before the claim is not delivered to the new owner.
    let source = try bench.watch(2, .fallingEdge, port: 91)
    bench.deliver()
    XCTAssertEqual(bench.keys, [])
    guard case .failure(.invalidRequest) = old.complete(),
      case .failure(.invalidRequest) = old.bind(port: 90, key: 2)
    else { return XCTFail("a released interrupt still worked") }
    bench.model.drive(line: 2, high: false)
    bench.deliver()
    XCTAssertEqual(bench.environment.notified.map(\.port), [91])
    XCTAssertEqual(source.noteDelivery(), .pending)
    try source.complete().get()
    // Releasing twice, or a line without one, is nothing.
    try line.releaseInterrupt().get()
    try line.releaseInterrupt().get()
    try line.configure(.output(high: true)).get()
  }

  func testLineWhoseDriverIsGoneLosesItsInterrupt() async throws {
    let bench = Bench()
    try await bench.start().get()
    _ = try bench.watch(2, .levelHigh, port: 95)
    _ = try bench.watch(3, .risingEdge, port: 96)
    bench.environment.deadPorts = [95]
    bench.model.drive(line: 2, high: true)
    bench.model.drive(line: 3, high: true)
    // The level still holds, but it does not storm: the line is off.
    XCTAssertEqual(bench.deliver(), 1)
    XCTAssertEqual(bench.environment.notified.map(\.port), [96])
    XCTAssertFalse(bench.model.interruptAsserted)
    XCTAssertEqual(bench.model.enabledLines & 0b100, 0)
    // And it can be claimed by a new driver.
    _ = try bench.watch(2, .levelHigh, port: 97)
    bench.deliver()
    XCTAssertEqual(bench.environment.notified.last?.port, 97)
  }

  func testControllerWithoutAnInterruptOffersLinesButNoInterrupts() async throws {
    let bench = Bench()
    bench.environment.hasInterrupt = false
    try await bench.start().get()
    let line = try bench.line(1)
    try line.configure(.output(high: true)).get()
    XCTAssertTrue(bench.model.level(line: 1))
    guard case .failure(.unsupported) = try bench.line(2).interrupt(trigger: .risingEdge) else {
      return XCTFail("an interrupt was promised that cannot arrive")
    }
  }

  // MARK: Power and removal

  func testSuspendSilencesLinesAndResumeRestoresEverythingAfterPowerLoss() async throws {
    let bench = Bench()
    try await bench.start().get()
    try bench.line(0).configure(.output(high: true)).get()
    try bench.line(1).configure(.output(high: false)).get()
    let edge = try bench.watch(4, .fallingEdge)
    let level = try bench.watch(5, .levelHigh)
    bench.model.drive(line: 4, high: true)
    bench.deliver()
    XCTAssertEqual(bench.keys, [])

    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .on) else {
      return XCTFail("on was taken for a suspended state")
    }
    try await bench.driver.suspend(target: .off).get()
    // Outputs hold while there is power; nothing interrupts.
    XCTAssertTrue(bench.model.level(line: 0))
    bench.model.drive(line: 5, high: true)
    XCTAssertFalse(bench.model.interruptAsserted)
    guard case .failure(.invalidRequest) = try bench.line(0).write(high: false) else {
      return XCTFail("a suspended controller was written")
    }
    bench.model.drive(line: 5, high: false)

    bench.model.powerCycle()
    XCTAssertFalse(bench.model.isOutput(line: 0))
    try await bench.driver.resume().get()
    XCTAssertTrue(bench.model.isOutput(line: 0))
    XCTAssertTrue(bench.model.level(line: 0))
    XCTAssertTrue(bench.model.isOutput(line: 1))
    XCTAssertFalse(bench.model.level(line: 1))
    XCTAssertEqual(bench.deliver(), 0)
    // Both interrupts work as before, with their triggers.
    bench.model.drive(line: 4, high: false)
    bench.model.drive(line: 5, high: true)
    bench.deliver()
    XCTAssertEqual(Set(bench.keys), [4, 5])
    XCTAssertEqual(edge.noteDelivery(), .pending)
    try edge.complete().get()
    XCTAssertEqual(level.noteDelivery(), .pending)
    bench.model.drive(line: 5, high: false)
    try level.complete().get()
    XCTAssertEqual(bench.deliver(), 0)
    guard case .failure(.invalidRequest) = await bench.driver.resume() else {
      return XCTFail("resumed while running")
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStopSilencesInterruptsKeepsOutputsAndEndsTheFamily() async throws {
    for reason in [StopReason.unbind, .update, .shutdown, .restartRequested] {
      let bench = Bench()
      try await bench.start().get()
      try bench.line(0).configure(.output(high: true)).get()
      let source = try bench.watch(4, .levelHigh)
      let bus = try bench.bus
      try await bench.driver.stop(reason: reason).get()
      bench.model.drive(line: 4, high: true)
      XCTAssertFalse(bench.model.interruptAsserted)
      XCTAssertTrue(bench.model.level(line: 0))
      XCTAssertEqual(bus.read(line: 0), .failure(.deviceRemoved))
      guard case .failure(.deviceRemoved) = bus.write(line: 0, high: false) else {
        return XCTFail("a stopped controller was written")
      }
      _ = source.noteDelivery()
      guard case .failure(.deviceRemoved) = source.complete() else {
        return XCTFail("a stopped controller completed an interrupt")
      }
      try await bench.driver.stop(reason: reason).get()
      bench.driver.interruptDelivered()
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testRemovalIsReportedAndNothingTouchesTheControllerAfterwards() async throws {
    let bench = Bench()
    try await bench.start().get()
    bench.model.remove()
    XCTAssertEqual(try bench.line(0).read(), .failure(.deviceRemoved))
    let accesses = bench.model.accesses
    XCTAssertEqual(try bench.line(0).read(), .failure(.deviceRemoved))
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(bench.model.accesses, accesses)

    let leaving = Bench()
    try await leaving.start().get()
    _ = try leaving.watch(4, .levelHigh)
    try await leaving.driver.prepareForRemoval().get()
    leaving.model.drive(line: 4, high: true)
    XCTAssertFalse(leaving.model.interruptAsserted)
    XCTAssertEqual(try leaving.line(0).read(), .failure(.deviceRemoved))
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

  // MARK: Cost

  func testOperationCostStaysFlat() async throws {
    let bench = Bench()
    try await bench.start().get()
    let line = try bench.line(0)
    try line.configure(.output(high: false)).get()
    let source = try bench.watch(7, .bothEdges)
    func cost(_ body: () throws -> Void) rethrows -> Int {
      let before = bench.model.accesses
      try body()
      return bench.model.accesses - before
    }
    func round(_ high: Bool) throws {
      try line.write(high: high).get()
      _ = try line.read().get()
      bench.model.drive(line: 7, high: high)
      bench.deliver()
      _ = source.noteDelivery()
      try source.complete().get()
    }
    let early = try cost { try round(true) }
    for index in 0..<20_000 { try round(index % 2 == 1) }
    let late = try cost { try round(false) }
    XCTAssertEqual(late, early)
    XCTAssertEqual(bench.keys.count, 20_002)
    // A write is one register access and a read is one.
    XCTAssertEqual(try cost { try line.write(high: false).get() }, try cost { _ = try line.read().get() })
  }
}

/// A deterministic generator, so a failing case can be replayed.
struct Lehmer: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 11 | state << 53
  }
}
