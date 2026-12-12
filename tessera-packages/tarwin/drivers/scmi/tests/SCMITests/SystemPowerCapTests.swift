import PlatformServices
import SCMI
import SCMISimulation
import TarwinDeviceKit
import XCTest

/// The system-power and powercap protocols over the model platform:
/// discovery, exact wire forms, refusal before the platform is asked, and
/// the cost of the operations however many domains there are.
final class SystemPowerCapTests: XCTestCase {
  /// A board with both protocols beside the usual resources.
  func powerBoard() -> SimulatedSCMIConfiguration {
    var configuration = board()
    configuration.hasSystemPower = true
    var cluster = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    cluster.sustainablePower = 1_500_000
    cluster.accuracy = 5_000
    cluster.power = 900_000
    var gpu = SimulatedSCMIPowercapDomain(
      name: "the-graphics-processor-cluster", cap: 3_000_000)
    gpu.parent = 0
    gpu.powerUnit = 2
    configuration.powercapDomains = [cluster, gpu]
    return configuration
  }

  func testSystemPowerIsDiscoveredAndRead() async throws {
    let bench = try await Bench.started(powerBoard())
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    XCTAssertEqual(bench.manager.properties["scmi.system-power"], .u64(1))
    let state = systemPower.state()
    if case .success(let state) = state {
      XCTAssertEqual(state, .powerUp)
    } else {
      XCTFail("state failed: \(state)")
    }
  }

  func testAbsentProtocolHasNoSurface() async throws {
    let bench = try await Bench.started(board())
    XCTAssertNil(bench.driver.systemPower)
    XCTAssertNil(bench.driver.powercaps)
    XCTAssertNil(bench.manager.properties["scmi.system-power"])
  }

  func testSetSystemPowerStateWireForm() async throws {
    let bench = try await Bench.started(powerBoard())
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    try systemPower.setState(.shutdown, graceful: true).get()
    XCTAssertEqual(bench.model.systemPowerHistory, ["shutdown graceful"])
    XCTAssertEqual(bench.model.systemPowerState, 0)
    // The exact wire form: flags, then the state, and nothing else.
    let commands = bench.model.commands()
    guard let last = commands.last else { return XCTFail("no commands") }
    XCTAssertEqual(last.protocol, SCMIProtocolID.systemPower)
    XCTAssertEqual(last.message, 0x3)
  }

  func testForcefulColdReset() async throws {
    let bench = try await Bench.started(powerBoard())
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    try systemPower.setState(.coldReset, graceful: false).get()
    XCTAssertEqual(bench.model.systemPowerHistory, ["cold-reset forceful"])
  }

  func testPowerUpRequestIsRefusedBeforeThePlatformIsAsked() async throws {
    let bench = try await Bench.started(powerBoard())
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    let before = bench.model.commandCount
    XCTAssertTrue(isInvalid(systemPower.setState(.powerUp)))
    XCTAssertTrue(isInvalid(systemPower.setState(.other(9))))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.systemPowerHistory, [])
  }

  func testUndefinedStateAnswerIsMalformedEvidence() async throws {
    let bench = try await Bench.started(powerBoard())
    bench.model.change { $0.systemPowerState = 7 }
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    XCTAssertTrue(isHardware(systemPower.state()))
  }

  func testVendorDefinedStateAnswerIsOpaqueEvidence() async throws {
    let bench = try await Bench.started(powerBoard())
    bench.model.change { $0.systemPowerState = 0x8000_0007 }
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    XCTAssertEqual(try systemPower.state().get(), .other(0x8000_0007))
  }

  func testLateOnlyPlatformRefusesSynchronousTransition() async throws {
    var configuration = powerBoard()
    configuration.synchronousSystemPower = false
    let bench = try await Bench.started(configuration)
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    XCTAssertTrue(isUnsupported(systemPower.setState(.shutdown)))
    XCTAssertEqual(bench.model.systemPowerHistory, [])
  }

  func testPowercapVersionFourCanBeNegotiatedToTheImplementedWire() async throws {
    var configuration = powerBoard()
    configuration.powercapVersion = 0x4_0000
    configuration.negotiableVersions[SCMIProtocolID.powercap] = [0x3_0000]
    let bench = try await Bench.started(configuration)

    XCTAssertEqual(
      bench.model.commands().filter { $0.protocol == SCMIProtocolID.powercap }.map { $0.message },
      [0x0, 0x10, 0x1])
    var negotiated: UInt32 = 0
    bench.model.change { negotiated = $0.powercapVersion }
    XCTAssertEqual(negotiated, 0x3_0000)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertEqual(try powercaps.describe(domain: 0).get().name, "cpu-cluster")
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPowercapDescription() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertEqual(powercaps.domainCount, 2)
    XCTAssertEqual(bench.manager.properties["powercap-domain.count"], .u64(2))
    let description = try powercaps.describe(domain: 0).get()
    XCTAssertEqual(description.name, "cpu-cluster")
    XCTAssertEqual(description.powerScale, .microwatts)
    XCTAssertTrue(description.canSetCap)
    XCTAssertTrue(description.canMeasure)
    XCTAssertTrue(description.canSetMeasurementAveragingInterval)
    XCTAssertEqual(description.limits[0].minimumPowerCap, 100_000)
    XCTAssertEqual(description.limits[0].maximumPowerCap, 5_000_000)
    XCTAssertEqual(description.limits[0].powerCapStep, 10_000)
    XCTAssertEqual(description.minimumMeasurementAveragingIntervalMicroseconds, 1_000)
    XCTAssertEqual(description.maximumMeasurementAveragingIntervalMicroseconds, 1_000_000)
    XCTAssertEqual(description.sustainablePower, 1_500_000)
    XCTAssertEqual(description.accuracy, 5_000)
    XCTAssertNil(description.parent)
  }

  func testPowercapLongNameAndParent() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    let description = try powercaps.describe(domain: 1).get()
    XCTAssertEqual(description.name, "the-graphics-processor-cluster")
    XCTAssertEqual(description.powerScale, .milliwatts)
    XCTAssertEqual(description.parent, 0)
  }

  func testCapAndMeasurementIntervalRoundTrips() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 1_000_000)
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 100_000)
    try powercaps.setMeasurementAveragingInterval(domain: 0, microseconds: 250_000).get()
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 250_000)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000", "pai 250000"])
  }

  func testCapOutsideBoundsIsRefusedBeforeThePlatformIsAsked() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    // Discovery is asked once; after it, a refusal costs the platform nothing.
    _ = try powercaps.describe(domain: 0).get()
    let before = bench.model.commandCount
    XCTAssertTrue(isInvalid(powercaps.setCap(domain: 0, cap: 99_999)))
    XCTAssertTrue(isInvalid(powercaps.setCap(domain: 0, cap: 5_000_001)))
    XCTAssertTrue(isInvalid(powercaps.setMeasurementAveragingInterval(domain: 0, microseconds: 2_000_000)))
    XCTAssertEqual(bench.model.commandCount, before)
  }

  func testUnknownDomainIsRefused() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertTrue(isInvalid(powercaps.describe(domain: 2)))
    XCTAssertTrue(isInvalid(powercaps.cap(domain: 7)))
  }

  func testReadOnlyDomainRefusesSetsBeforeThePlatformIsAsked() async throws {
    var configuration = powerBoard()
    configuration.powercapDomains[0].canSetCap = false
    configuration.powercapDomains[0].canSetMai = false
    configuration.powercapDomains[0].canMeasure = false
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    // The attributes command is the one discovery command; nothing may
    // follow it for a refused operation.
    XCTAssertTrue(isUnsupported(powercaps.setCap(domain: 0, cap: 1_000_000)))
    XCTAssertTrue(isUnsupported(powercaps.setMeasurementAveragingInterval(domain: 0, microseconds: 100_000)))
    XCTAssertTrue(isUnsupported(powercaps.measurements(domain: 0)))
    XCTAssertEqual(bench.model.powercapDomains[0].history, [])
  }

  func testVersionTwoPowerAveragingIntervalMeasuresAndCaps() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 100_000)
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 100_000)
    try powercaps.setCappingAveragingInterval(domain: 0, microseconds: 250_000).get()
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 250_000)
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 250_000)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["pai 250000"])
    XCTAssertTrue(isInvalid(powercaps.cappingAveragingInterval(domain: 0, limit: 1)))
  }

  func testVersionThreeSeparatesMeasurementAndCappingIntervals() async throws {
    var configuration = powerBoard()
    configuration.powercapVersion = 0x3_0000
    configuration.powercapDomains[0].minimumMai = 2_000
    configuration.powercapDomains[0].maximumMai = 200_000
    configuration.powercapDomains[0].mai = 50_000
    configuration.powercapDomains[0].limits[0].minimumCai = 10_000
    configuration.powercapDomains[0].limits[0].maximumCai = 500_000
    configuration.powercapDomains[0].limits[0].cai = 100_000
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)

    let description = try powercaps.describe(domain: 0).get()
    XCTAssertEqual(description.minimumMeasurementAveragingIntervalMicroseconds, 2_000)
    XCTAssertEqual(description.maximumMeasurementAveragingIntervalMicroseconds, 200_000)
    XCTAssertTrue(description.canSetMeasurementAveragingInterval)
    XCTAssertTrue(description.canSetCappingAveragingInterval)
    XCTAssertEqual(description.limits.count, 1)
    XCTAssertEqual(description.limits[0].minimumCaiMicroseconds, 10_000)
    XCTAssertEqual(description.limits[0].maximumCaiMicroseconds, 500_000)
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 50_000)
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 100_000)
    try powercaps.setMeasurementAveragingInterval(domain: 0, microseconds: 60_000).get()
    try powercaps.setCappingAveragingInterval(domain: 0, microseconds: 120_000).get()
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 60_000)
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 120_000)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["mai 60000", "cai 120000"])
    XCTAssertEqual(
      bench.model.commands().filter { $0.protocol == SCMIProtocolID.powercap }.map { $0.message },
      [0x0, 0x1, 0x3, 0x6, 0xe, 0x7, 0xf, 0x6, 0xe])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testConcurrentPowerLimitsAreDescribedAndControlled() async throws {
    var configuration = powerBoard()
    configuration.powercapVersion = 0x3_0000
    var long = SimulatedSCMIPowercapLimit(name: "CPL0-long", cap: 2_000_000, cai: 100_000)
    long.minimumCai = 50_000
    long.maximumCai = 500_000
    var short = SimulatedSCMIPowercapLimit(name: "CPL1-short", cap: 700_000, cai: 5_000)
    short.minimumPowerCap = 200_000
    short.maximumPowerCap = 1_000_000
    short.minimumCai = 1_000
    short.maximumCai = 10_000
    configuration.powercapDomains[0].limits = [long, short]
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)

    let description = try powercaps.describe(domain: 0).get()
    XCTAssertEqual(description.limits.count, 2)
    XCTAssertEqual(description.limits[0].identifier, 0)
    XCTAssertEqual(description.limits[0].name, "CPL0-long")
    XCTAssertEqual(description.limits[0].minimumCaiMicroseconds, 50_000)
    XCTAssertEqual(description.limits[1].identifier, 1)
    XCTAssertEqual(description.limits[1].name, "CPL1-short")
    XCTAssertEqual(description.limits[1].minimumPowerCap, 200_000)
    XCTAssertEqual(description.limits[1].maximumCaiMicroseconds, 10_000)
    // The 128-byte answer area holds only one twelve-word descriptor, so
    // this also proves the driver walks both pages.
    XCTAssertEqual(
      bench.model.commands().filter { $0.protocol == SCMIProtocolID.powercap }.map { $0.message },
      [0x0, 0x1, 0x3, 0xd, 0xd])

    XCTAssertEqual(try powercaps.cap(domain: 0, limit: 1).get(), 700_000)
    try powercaps.setCap(domain: 0, limit: 1, cap: 400_000).get()
    XCTAssertEqual(try powercaps.cap(domain: 0, limit: 1).get(), 400_000)
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0, limit: 1).get(), 5_000)
    try powercaps.setCappingAveragingInterval(domain: 0, limit: 1, microseconds: 8_000).get()
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0, limit: 1).get(), 8_000)
    XCTAssertEqual(
      bench.model.powercapDomains[0].history, ["cpl1 cap 400000", "cpl1 cai 8000"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testOverlappingConcurrentPowerIntervalsAreMalformedEvidence() async throws {
    var configuration = powerBoard()
    configuration.powercapVersion = 0x3_0000
    var long = SimulatedSCMIPowercapLimit(name: "CPL0-long", cap: 2_000_000, cai: 100_000)
    long.minimumCai = 50_000
    long.maximumCai = 500_000
    var short = SimulatedSCMIPowercapLimit(name: "CPL1-short", cap: 700_000, cai: 60_000)
    short.minimumCai = 10_000
    short.maximumCai = 60_000
    configuration.powercapDomains[0].limits = [long, short]
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertTrue(isHardware(powercaps.describe(domain: 0)))
  }

  func testUnknownConcurrentPowerLimitIsRefusedBeforeThePlatform() async throws {
    var configuration = powerBoard()
    configuration.powercapVersion = 0x3_0000
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    _ = try powercaps.describe(domain: 0).get()
    let before = bench.model.commandCount
    XCTAssertTrue(isInvalid(powercaps.cap(domain: 0, limit: 1)))
    XCTAssertTrue(isInvalid(powercaps.setCap(domain: 0, limit: -1, cap: 100_000)))
    XCTAssertTrue(isInvalid(powercaps.cappingAveragingInterval(domain: 0, limit: 1)))
    XCTAssertTrue(
      isInvalid(powercaps.setCappingAveragingInterval(domain: 0, limit: 1, microseconds: 100_000)))
    XCTAssertEqual(bench.model.commandCount, before)
  }

  func testZeroCapDisablesAPowerLimit() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    try powercaps.setCap(domain: 0, cap: 0).get()
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 0)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 0"])
  }

  func testVersionThreeReadOnlyIntervalsAreRefusedBeforeThePlatform() async throws {
    var configuration = powerBoard()
    configuration.powercapVersion = 0x3_0000
    configuration.powercapDomains[0].canSetMai = false
    configuration.powercapDomains[0].canSetCai = false
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    _ = try powercaps.describe(domain: 0).get()
    let before = bench.model.commandCount
    XCTAssertTrue(
      isUnsupported(powercaps.setMeasurementAveragingInterval(domain: 0, microseconds: 100_000)))
    XCTAssertTrue(
      isUnsupported(powercaps.setCappingAveragingInterval(domain: 0, microseconds: 100_000)))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.powercapDomains[0].history, [])
  }

  func testMeasurements() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    let measurements = try powercaps.measurements(domain: 0).get()
    XCTAssertEqual(measurements.power, 900_000)
    XCTAssertEqual(measurements.averagingIntervalMicroseconds, 100_000)
  }

  func testInvertedBoundsAreMalformedEvidence() async throws {
    var configuration = powerBoard()
    configuration.powercapDomains[0].minimumPowerCap = 6_000_000
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertTrue(isHardware(powercaps.describe(domain: 0)))
  }

  func testReservedPowerUnitIsMalformedEvidence() async throws {
    var configuration = powerBoard()
    configuration.powercapDomains[0].powerUnit = 3
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertTrue(isHardware(powercaps.describe(domain: 0)))
  }

  func testVersionThreeZeroCapBoundIsMalformedEvidence() async throws {
    var configuration = powerBoard()
    configuration.powercapVersion = 0x3_0000
    configuration.powercapDomains[0].limits[0].minimumPowerCap = 0
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertTrue(isHardware(powercaps.describe(domain: 0)))
  }

  func testDescriptionIsAskedOnce() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    _ = try powercaps.describe(domain: 0).get()
    let before = bench.model.commandCount
    _ = try powercaps.describe(domain: 0).get()
    XCTAssertEqual(bench.model.commandCount, before)
  }

  func testOperationsCostOneCommandEach() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    _ = try powercaps.describe(domain: 0).get()
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    let (cap, capCommands) = bench.commands { try? powercaps.cap(domain: 0).get() }
    XCTAssertEqual(capCommands, 1)
    XCTAssertEqual(cap ?? 0, 2_000_000)
    let (_, setCommands) = bench.commands { _ = powercaps.setCap(domain: 0, cap: 1_500_000) }
    XCTAssertEqual(setCommands, 1)
    let (_, stateCommands) = bench.commands { _ = systemPower.state() }
    XCTAssertEqual(stateCommands, 1)
    let (_, measureCommands) = bench.commands { try? powercaps.measurements(domain: 0).get() }
    XCTAssertEqual(measureCommands, 1)
  }

  func testSuspendedInterfaceRefusesTransitions() async throws {
    let bench = try await Bench.started(powerBoard())
    _ = await bench.driver.suspend(target: .idle)
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    XCTAssertTrue(isInvalid(systemPower.setState(.shutdown)))
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertTrue(isInvalid(powercaps.cap(domain: 0)))
    _ = await bench.driver.resume()
    try systemPower.setState(.suspend).get()
  }

  func testSeededPowercapRun() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    var random = Lehmer(state: 99)
    for _ in 0..<200 {
      let domain = Int(random.next() % 2)
      let cap = UInt32(random.next() % 6_000_000)
      let result = powercaps.setCap(domain: domain, cap: cap)
      let description = try powercaps.describe(domain: domain).get()
      if cap == 0
        || cap >= description.limits[0].minimumPowerCap && cap <= description.limits[0].maximumPowerCap
      {
        try result.get()
        XCTAssertEqual(try powercaps.cap(domain: domain).get(), cap)
      } else {
        XCTAssertTrue(isInvalid(result))
      }
    }
  }

  func testSystemPowerNotificationSubscriptionAndGracefulShutdownEvent() async throws {
    var configuration = powerBoard()
    configuration.hasEventChannel = true
    let bench = try await Bench.started(configuration)
    let systemPower = try XCTUnwrap(bench.driver.systemPower)

    try systemPower.setNotifications(enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [1])
    XCTAssertEqual(bench.model.systemPowerHistory, ["notifications on"])
    XCTAssertTrue(bench.model.systemPowerNotificationsEnabled)

    bench.model.emitSystemPowerTransition(0, graceful: true, agent: 8, timeoutMilliseconds: 5_000)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try systemPower.takeEvents().get(),
      SCMISystemPowerEventDrain(
        events: [
          SCMISystemPowerEvent(
            agent: 8, graceful: true, state: .shutdown, timeoutMilliseconds: 5_000)
        ], dropped: 0))
    XCTAssertEqual(bench.model.systemPowerNotifications, 1)
    XCTAssertEqual(bench.driver.counters.unexpectedEvents, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSystemPowerForcefulNotificationHasNoTimeoutEvidence() async throws {
    var configuration = powerBoard()
    configuration.hasEventChannel = true
    let bench = try await Bench.started(configuration)
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    try systemPower.setNotifications(enabled: true).get()

    bench.model.emitSystemPowerTransition(1, graceful: false, agent: 3)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try systemPower.takeEvents().get(),
      SCMISystemPowerEventDrain(
        events: [
          SCMISystemPowerEvent(
            agent: 3, graceful: false, state: .coldReset, timeoutMilliseconds: nil)
        ], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSystemPowerVendorNotificationPreservesOpaqueParameters() async throws {
    var configuration = powerBoard()
    configuration.hasEventChannel = true
    let bench = try await Bench.started(configuration)
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    try systemPower.setNotifications(enabled: true).get()

    bench.model.emitSystemPowerNotification(payload: [6, 0, 0x8000_0007, 0, 44, 55])
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try systemPower.takeEvents().get(),
      SCMISystemPowerEventDrain(
        events: [
          SCMISystemPowerEvent(
            agent: 6, graceful: false, state: .other(0x8000_0007),
            timeoutMilliseconds: nil, vendorParameters: [44, 55])
        ], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSystemPowerNotificationsRequireTheLaneAndRejectMalformedEvidence() async throws {
    let synchronous = try await Bench.started(powerBoard())
    let synchronousPower = try XCTUnwrap(synchronous.driver.systemPower)
    XCTAssertTrue(isUnsupported(synchronousPower.setNotifications(enabled: true)))

    var configuration = powerBoard()
    configuration.hasEventChannel = true
    let bench = try await Bench.started(configuration)
    let systemPower = try XCTUnwrap(bench.driver.systemPower)

    bench.model.emitSystemPowerTransition(4, graceful: true)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(bench.driver.counters.unexpectedEvents, 1)

    try systemPower.setNotifications(enabled: true).get()
    bench.model.emitSystemPowerNotification(payload: [0, 2, 4, 0])
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try systemPower.takeEvents().get(), SCMISystemPowerEventDrain(events: [], dropped: 0))
    XCTAssertTrue(bench.manager.journal.lines.contains { $0.contains("platform event not serviced") })

    bench.model.emitSystemPowerNotification(payload: [0, 1, 1, 10])
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try systemPower.takeEvents().get(), SCMISystemPowerEventDrain(events: [], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }
}
