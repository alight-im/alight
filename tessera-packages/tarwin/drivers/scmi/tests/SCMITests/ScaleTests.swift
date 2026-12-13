import PlatformServices
import SCMI
import SCMISimulation
import TarwinDeviceKit
import XCTest

/// What each operation costs the platform, and that it does not cost more
/// as the platform has more resources. Counts are asserted; times are
/// printed.
final class ScaleTests: XCTestCase {
  private func measure(_ name: String, _ count: Int, _ body: () throws -> Void) rethrows {
    let clock = ContinuousClock()
    let start = clock.now
    try body()
    let elapsed = clock.now - start
    let nanoseconds =
      Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
    print("benchmark \(name): \(Int(nanoseconds / Double(count))) ns each over \(count)")
  }

  private func platform(_ count: Int) -> SimulatedSCMIConfiguration {
    var configuration = SimulatedSCMIConfiguration()
    configuration.clocks = (0..<count).map {
      SimulatedSCMIClock(
        name: "clock\($0)", rates: .range(lowest: 1000, highest: 1_000_000_000, step: 1000),
        hertz: 1000)
    }
    configuration.regulators = (0..<count).map {
      SimulatedSCMIRegulator(
        name: "supply\($0)", levels: .range(lowest: 0, highest: 2_000_000, step: 1000),
        microvolts: 0)
    }
    configuration.resets = (0..<count).map { SimulatedSCMIReset(name: "reset\($0)") }
    configuration.domains = (0..<count).map { SimulatedSCMIPowerDomain(name: "domain\($0)") }
    configuration.performanceVersion = 0x4_0001
    configuration.performanceDomains = (0..<count).map {
      var domain = SimulatedSCMIPerformanceDomain(
        name: "pace\($0)",
        levels: [
          SimulatedSCMIPerformanceLevel(level: 100, powerCost: 10, transitionLatencyMicroseconds: 5),
          SimulatedSCMIPerformanceLevel(level: 200, powerCost: 20, transitionLatencyMicroseconds: 5),
          SimulatedSCMIPerformanceLevel(level: 400, powerCost: 50, transitionLatencyMicroseconds: 5),
        ], currentLevel: 100)
      domain.sustainedPerformanceLevel = 400
      domain.canReduceSustainedLevel = true
      // The operation benchmark uses the last resource; only it needs the
      // fastchannel regions, so 60,000-resource scale evidence does not
      // spend its memory modeling unused transport for every other domain.
      domain.fastchannels = $0 == count - 1
      domain.qosCapabilities = [
        SimulatedSCMIPerformanceQoS(
          type: .relativePriority, subtype: .boost, attribute: 8, name: "boost",
          value: 1, defaultValue: 1)
      ]
      return domain
    }
    return configuration
  }

  private func pinScaleConfiguration(_ count: Int) -> SimulatedSCMIConfiguration {
    var configuration = SimulatedSCMIConfiguration()
    configuration.pins = (0..<count).map { SimulatedSCMIPin(name: "pin\($0)") }
    configuration.pinGroups = [
      SimulatedSCMIPinGroup(name: "first-pin", pins: [0]),
      SimulatedSCMIPinGroup(name: "last-pin", pins: [count - 1]),
    ]
    configuration.pinFunctions = [SimulatedSCMIPinFunction(name: "signal", groups: [1])]
    return configuration
  }

  private func startedPinScaleBench(_ count: Int) async throws -> Bench {
    let handles = (1...count).map { UInt32($0) }
    let states = [
      SCMIPinControlStateDescription(
        name: "active", firmwareHandle: 0x1_0000, groups: ["last-pin"], function: "signal",
        configuration: PinConfiguration(driveStrength: 1))
    ] + (0..<count).map {
      SCMIPinControlStateDescription(
        name: "pin-state-\($0)", firmwareHandle: handles[$0], pins: ["pin\($0)"])
    }
    let bench = Bench(pinScaleConfiguration(count))
    bench.environment.pinDescription = SCMIPinControlDescription(states: states)
    try await bench.start().get()
    return bench
  }

  func testPinOperationsCostTheSameOnTheLastOfManyResources() async throws {
    var costs: [[Int]] = []
    for count in [2, 60_000] {
      let bench = try await startedPinScaleBench(count)
      let pins = try bench.pins
      let last = count - 1
      // Resolve descriptions, the group inverse and every cached name before
      // measurement. Those one-time costs are startup evidence, not part of
      // an operation's steady cost.
      try pins.select(state: 0, replacing: nil).get()
      try pins.release(state: 0).get()
      _ = try pins.multiplexer(pin: last).get()
      _ = try pins.configuration(pin: last).get()
      _ = try pins.describe(pin: last).get()
      XCTAssertEqual(try pins.state(firmwareHandle: UInt32(count)).get(), count)

      let rounds = 2000
      var cost: [Int] = []
      func run(_ name: String, _ body: (Int) throws -> Void) throws {
        let before = bench.model.commandCount
        try measure("\(name) among \(count)", rounds) {
          for round in 0..<rounds { try body(round) }
        }
        cost.append(bench.model.commandCount - before)
      }
      try run("pin state select") { _ in
        try pins.select(state: 0, replacing: nil).get()
        try pins.release(state: 0).get()
      }
      try run("pin configure") { _ in
        try pins.configure(pin: last, PinConfiguration(driveStrength: 2)).get()
      }
      try run("pin multiplexer") { _ in _ = try pins.multiplexer(pin: last).get() }
      try run("pin configuration") { _ in _ = try pins.configuration(pin: last).get() }
      try run("pin description") { _ in _ = try pins.describe(pin: last).get() }
      try run("pin state description") { _ in _ = try pins.describe(state: 0).get() }
      try run("pin firmware lookup") { _ in
        _ = try pins.state(firmwareHandle: UInt32(count)).get()
      }
      XCTAssertEqual(bench.model.findings, [])
      costs.append(cost)
    }
    XCTAssertEqual(costs[0], costs[1])
  }

  func testStartingCostsTheSameHoweverManyResourcesThePlatformHas() async throws {
    var costs: [Int] = []
    for count in [2, 60_000] {
      let bench = Bench(platform(count))
      var result: Result<Void, DriverError> = .success(())
      let clock = ContinuousClock()
      let start = clock.now
      result = await bench.start()
      let elapsed = clock.now - start
      try result.get()
      print("benchmark start with \(count) of each: \(elapsed)")
      XCTAssertEqual(try bench.clocks.clockCount, count)
      costs.append(bench.model.commandCount)
    }
    XCTAssertEqual(costs[0], costs[1])
  }

  func testAnOperationCostsTheSameOnTheLastOfManyResources() async throws {
    var costs: [[Int]] = []
    for count in [2, 60_000] {
      let bench = try await Bench.started(platform(count))
      let clocks = try bench.clocks
      let regulators = try bench.regulators
      let resets = try bench.resets
      let domains = try bench.domains
      let performance = try bench.performance
      let last = count - 1
      let qosCapability = try performance.describe(domain: last).get().qosCapabilities[0].capability
      // QoS fastchannels are discovered lazily by exact capability and
      // message. Warm that immutable discovery before measuring steady
      // operations, as the other families' descriptions already are.
      try performance.setQoSConfiguration(domain: last, capability: qosCapability, value: 1).get()
      _ = try performance.qosConfiguration(domain: last, capability: qosCapability).get()
      try performance.reduceSustainedLevel(domain: last, level: 100).get()
      let rounds = 2000
      var cost: [Int] = []
      func run(_ name: String, _ body: (Int) throws -> Void) throws {
        let before = bench.model.commandCount
        try measure("\(name) among \(count)", rounds) {
          for round in 0..<rounds { try body(round) }
        }
        cost.append(bench.model.commandCount - before)
      }
      try run("clock enable") { try clocks.setEnabled(clock: last, $0 % 2 == 0).get() }
      try run("clock enabled?") { _ in _ = try clocks.isEnabled(clock: last).get() }
      try run("clock rate set") {
        _ = try clocks.setRate(clock: last, hertz: UInt64(1000 + $0 * 1000), rounding: .down).get()
      }
      try run("clock rate") { _ in _ = try clocks.rate(clock: last).get() }
      try run("regulator enable") { try regulators.setEnabled(regulator: last, $0 % 2 == 0).get() }
      try run("regulator level set") {
        try regulators.setVoltage(regulator: last, microvolts: Int64($0) * 1000).get()
      }
      try run("regulator level") { _ in _ = try regulators.voltage(regulator: last).get() }
      try run("reset assert") { try resets.setAsserted(reset: last, $0 % 2 == 0).get() }
      try run("reset pulse") { _ in try resets.pulse(reset: last).get() }
      try run("power domain set") { try domains.setOn(domain: last, $0 % 2 == 0).get() }
      try run("power domain state") { _ in _ = try domains.state(domain: last).get() }
      try run("performance level set") { round in
        try performance.setLevel(domain: last, level: round % 2 == 0 ? 200 : 400).get()
      }
      try run("performance level") { _ in _ = try performance.level(domain: last).get() }
      try run("performance limits set") { _ in
        try performance.setLimits(domain: last, PerformanceLimits(lower: 100, upper: 400)).get()
      }
      try run("performance limits") { _ in _ = try performance.limits(domain: last).get() }
      try run("performance QoS set") { round in
        try performance.setQoSConfiguration(
          domain: last, capability: qosCapability, value: round % 2 == 0 ? 1 : 2).get()
      }
      try run("performance QoS") { _ in
        _ = try performance.qosConfiguration(domain: last, capability: qosCapability).get()
      }
      try run("performance QoS reset") { _ in
        try performance.resetQoSConfiguration(
          domain: last, capability: qosCapability, scope: .domain).get()
      }
      try run("performance sustained reduction") { _ in
        try performance.reduceSustainedLevel(domain: last, level: 100).get()
      }
      // What a resource is, is asked once.
      try run("clock description") { _ in _ = try clocks.describe(clock: last).get() }
      try run("regulator description") { _ in
        _ = try regulators.describe(regulator: last).get()
      }
      try run("reset description") { _ in _ = try resets.describe(reset: last).get() }
      try run("power domain description") { _ in _ = try domains.describe(domain: last).get() }
      try run("performance description") { _ in
        _ = try performance.describe(domain: last).get()
      }
      XCTAssertEqual(bench.model.findings, [])
      costs.append(cost)
    }
    XCTAssertEqual(costs[0], costs[1])
    // Describing again and again costs the platform less than a command a
    // time.
    for described in costs[1].suffix(5) { XCTAssertLessThan(described, 10) }
  }

  func testACommandReadsAndWritesOnlyItsOwnValuesOfTheArea() async throws {
    var accesses: [Int] = []
    for bytes in [128, 65_536] as [UInt64] {
      var configuration = platform(4)
      configuration.areaBytes = bytes
      let bench = try await Bench.started(configuration)
      let before = bench.model.accesses
      try bench.clocks.setEnabled(clock: 3, true).get()
      _ = try bench.clocks.rate(clock: 3).get()
      accesses.append(bench.model.accesses - before)
    }
    XCTAssertEqual(accesses[0], accesses[1])
  }
}
