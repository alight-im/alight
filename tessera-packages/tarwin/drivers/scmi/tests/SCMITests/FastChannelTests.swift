import PlatformServices
import SCMI
import SCMISimulation
import TarwinDeviceKit
import XCTest

final class FastChannelTests: XCTestCase {
  /// A domain advertising fastchannels uses operational memory for level
  /// and limit operations. Discovery is command traffic once; the warmed
  /// operations themselves do not reach the command area.
  func testPerformanceFastchannelsCarryOperationsWithoutCommands() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    // The first access pays immutable domain and fastchannel discovery.
    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    let commands = bench.model.commandCount
    var accesses = bench.model.fastChannelAccesses

    try performance.setLevel(domain: 0, level: 400).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    // One level word and one exact-width doorbell store; the model's zero
    // preserve mask means the doorbell is not read first.
    accesses += 2
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 400)

    XCTAssertEqual(try performance.level(domain: 0).get(), 400)
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 1
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)

    try performance.setLimits(domain: 0, PerformanceLimits(lower: 100, upper: 200)).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    // Maximum, minimum and the doorbell, in that order of cost.
    accesses += 3
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.performanceDomains[0].lowerLimit, 100)
    XCTAssertEqual(bench.model.performanceDomains[0].upperLimit, 200)

    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: 100, upper: 200))
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 2
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)

    // Clearing a side is its effective table boundary in fastchannel
    // memory too; zero remains the wire's partial-update sentinel.
    try performance.setLimits(domain: 0, PerformanceLimits(lower: nil, upper: 200)).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 3
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.performanceDomains[0].lowerLimit, 100)
    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: nil, upper: 200))
    accesses += 2
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Version 4.1's sustained-reduction operation uses its own one-word
  /// operational memory. Reduction does not rewrite the platform-specified
  /// attribute, so a later fastchannel write can revert up to that ceiling.
  func testSustainedReductionFastchannelCarriesTheExactLevel() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].canReduceSustainedLevel = true
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    try performance.reduceSustainedLevel(domain: 0, level: 100).get()
    XCTAssertEqual(bench.model.performanceDomains[0].reducedSustainedPerformanceLevel, 100)
    let commands = bench.model.commandCount
    var accesses = bench.model.fastChannelAccesses

    try performance.reduceSustainedLevel(domain: 0, level: 200).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 2
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.performanceDomains[0].reducedSustainedPerformanceLevel, 200)
    XCTAssertEqual(bench.model.performanceDomains[0].sustainedPerformanceLevel, 200)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Level zero is the same control evidence in fastchannel memory as in
  /// the command payload: autonomous selection where advertised, and an
  /// accepted no-change request on the non-indexed wire without it.
  func testAutonomousAndIgnoredZeroUseFastchannelsExactly() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].autonomousPerformance = true
    configuration.performanceDomains[1].fastchannels = true
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    try performance.setLevel(domain: 0, level: 0).get()
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 200)
    try performance.setLevel(domain: 1, level: 0).get()
    XCTAssertEqual(bench.model.performanceDomains[1].currentLevel, 50)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Version 4.1 QoS channels are unique by domain, message and exact
  /// capability descriptor. The EDP8 control is the protocol's one byte-wide
  /// payload; another control of the same domain uses its own word channel.
  /// Reset remains command traffic because its scope flags have no
  /// fastchannel representation.
  func testQoSFastchannelsAreCapabilitySpecificAndByteExact() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].qosCapabilities = [
      SimulatedSCMIPerformanceQoS(
        type: .relativePriority, subtype: .boost, attribute: 8, name: "boost",
        value: 3, defaultValue: 1),
      SimulatedSCMIPerformanceQoS(
        type: .efficiencyDefinedPerformance, subtype: .efficiencyDefinedPerformance8Bit,
        attribute: 255, name: "edp", value: 20, defaultValue: 10),
    ]
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance
    let boost = try XCTUnwrap(
      PerformanceQoSCapability(type: .relativePriority, subtype: .boost))
    let edp = try XCTUnwrap(
      PerformanceQoSCapability(
        type: .efficiencyDefinedPerformance, subtype: .efficiencyDefinedPerformance8Bit))

    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 3)
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: edp).get(), 20)
    let descriptions = zip(bench.model.commands(), bench.model.commandParameters())
      .filter { $0.0.0 == 0x13 && $0.0.1 == 0xb }
      .map { $0.1 }
    XCTAssertTrue(descriptions.contains([0, 0x21, boost.descriptor]))
    XCTAssertTrue(descriptions.contains([0, 0x21, edp.descriptor]))

    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 8).get()
    try performance.setQoSConfiguration(domain: 0, capability: edp, value: 250).get()
    let commands = bench.model.commandCount
    var accesses = bench.model.fastChannelAccesses

    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 7).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 2
    try performance.setQoSConfiguration(domain: 0, capability: edp, value: 240).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 2
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 7)
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 2
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: edp).get(), 240)
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 2
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 7)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[1].value, 240)

    let beforeReset = bench.model.commandCount
    try performance.resetQoSConfiguration(
      domain: 0, capability: boost, scope: .domain).get()
    XCTAssertEqual(bench.model.commandCount, beforeReset + 1)
    XCTAssertEqual(bench.model.commands(since: beforeReset).map { $0.message }, [0x20])
    XCTAssertEqual(
      bench.model.commandParameters(since: beforeReset).first, [0, boost.descriptor, 4, 0])
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// A QoS set channel without a doorbell is the polling form: input memory
  /// is exact immediately, the platform applies it when its polling time
  /// advances, and no command transaction is invented in either phase.
  func testPolledQoSFastchannelAppliesWhenPlatformTimeAdvances() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].fastchannelDoorbell = false
    configuration.performanceDomains[0].qosCapabilities = [
      SimulatedSCMIPerformanceQoS(
        type: .relativePriority, subtype: .boost, attribute: 8, name: "boost",
        value: 3, defaultValue: 1)
    ]
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance
    let boost = try XCTUnwrap(
      PerformanceQoSCapability(type: .relativePriority, subtype: .boost))

    // Warm the independent get channel's one-time discovery before the
    // steady-state command measurement.
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 3)
    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 6).get()
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 3)
    let commands = bench.model.commandCount
    bench.model.advance(nanoseconds: 1)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 6)
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 6)
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// QoS fastchannel evidence is independent too. A domain with operational
  /// level channels but no QoS channel evidence keeps QoS operations on the
  /// exact descriptor-carrying command form.
  func testQoSFallsBackToCommandsWithoutChannelEvidence() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].fastchannelMessages = [0x7, 0x8]
    configuration.performanceDomains[0].qosCapabilities = [
      SimulatedSCMIPerformanceQoS(
        type: .relativePriority, subtype: .boost, attribute: 8, name: "boost",
        value: 3, defaultValue: 1)
    ]
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance
    let boost = try XCTUnwrap(
      PerformanceQoSCapability(type: .relativePriority, subtype: .boost))

    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 7).get()
    // The first get pays one-time evidence that this operation has no
    // fastchannel; the second is the steady-state command form.
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 7)
    let beforeGet = bench.model.commandCount
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 7)
    XCTAssertEqual(bench.model.commandCount, beforeGet + 1)
    XCTAssertEqual(bench.model.commands(since: beforeGet).map { $0.message }, [0x21])
    XCTAssertEqual(
      bench.model.commandParameters(since: beforeGet).first, [0, boost.descriptor])
    XCTAssertEqual(bench.model.findings, [])
  }

  /// QoS channel size evidence is exact as well: an EDP8 channel claiming
  /// more than its one byte is malformed firmware evidence rather than a
  /// wider payload the driver may improvise.
  func testMalformedQoSFastchannelSizeIsHardwareEvidence() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].qosCapabilities = [
      SimulatedSCMIPerformanceQoS(
        type: .efficiencyDefinedPerformance, subtype: .efficiencyDefinedPerformance8Bit,
        attribute: 255, name: "edp", value: 20, defaultValue: 10)
    ]
    configuration.malformedFastchannelSizes = true
    let bench = try await Bench.started(configuration)
    let edp = try XCTUnwrap(
      PerformanceQoSCapability(
        type: .efficiencyDefinedPerformance, subtype: .efficiencyDefinedPerformance8Bit))
    XCTAssertTrue(isHardware(try bench.performance.qosConfiguration(domain: 0, capability: edp)))
  }

  /// A nonzero preserve mask makes the doorbell an exact read-modify-write:
  /// the payload store, the doorbell read and then the doorbell store are
  /// three memory accesses, while the operation still uses no command.
  func testDoorbellPreserveMaskIsReadBeforeTheExactWrite() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.fastchannelDoorbellPreserveMask = 4
    configuration.fastchannelDoorbellInitialValue = 4
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    let commands = bench.model.commandCount
    var accesses = bench.model.fastChannelAccesses
    try performance.setLevel(domain: 0, level: 400).get()
    accesses += 3
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(
      bench.model.fastChannelDoorbellValue(protocolID: 0x13, domain: 0, message: 0x7), 5)
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 400)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// The indexed performance wire is transport evidence, so fastchannel
  /// memory carries positions exactly as command payloads do while the
  /// family continues to see levels.
  func testFastchannelsUseTheIndexedWireExactly() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    var domain = configuration.performanceDomains[0]
    domain.fastchannels = true
    domain.indexing = true
    domain.levels[0].index = 7
    domain.levels[1].index = 3
    domain.levels[2].index = 9
    configuration.performanceDomains[0] = domain
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    let described = zip(bench.model.commands(), bench.model.commandParameters()).filter {
      $0.0.0 == 0x13 && $0.0.1 == 0xb
    }
    XCTAssertFalse(described.isEmpty)
    for (_, parameters) in described {
      XCTAssertEqual(parameters.count, 3)
      XCTAssertEqual(parameters.last, 0)
    }
    let commands = bench.model.commandCount
    try performance.setLevel(domain: 0, level: 400).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 400)
    XCTAssertEqual(try performance.level(domain: 0).get(), 400)

    try performance.setLimits(domain: 0, PerformanceLimits(lower: 100, upper: 200)).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.performanceDomains[0].lowerLimit, 100)
    XCTAssertEqual(bench.model.performanceDomains[0].upperLimit, 200)
    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: 100, upper: 200))
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Performance protocol 4.0 already has indexing and fastchannels, but
  /// its DESCRIBE_FASTCHANNEL request is still only domain and message;
  /// the capability selector arrives in 4.1.
  func testVersion40PerformanceFastchannelDescribeHasNoCapabilityWord() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0000
    var domain = configuration.performanceDomains[0]
    domain.fastchannels = true
    domain.indexing = true
    domain.levels[0].index = 7
    domain.levels[1].index = 3
    domain.levels[2].index = 9
    configuration.performanceDomains[0] = domain
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    let described = zip(bench.model.commands(), bench.model.commandParameters()).filter {
      $0.0.0 == 0x13 && $0.0.1 == 0xb
    }
    XCTAssertFalse(described.isEmpty)
    for (_, parameters) in described {
      XCTAssertEqual(parameters.count, 2)
    }
    let commands = bench.model.commandCount
    try performance.setLevel(domain: 0, level: 100).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Message evidence is independent. A domain whose level operations are
  /// fastchannels but whose limits operations are not keeps the exact
  /// command form for limits; the transport choice of one never changes
  /// the wire shape of the other.
  func testFastchannelsFallBackPerMessage() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].fastchannelMessages = [0x7, 0x8]
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    let commandsAfterDiscovery = bench.model.commandCount
    try performance.setLevel(domain: 0, level: 200).get()
    XCTAssertEqual(bench.model.commandCount, commandsAfterDiscovery)
    XCTAssertEqual(try performance.level(domain: 0).get(), 200)
    XCTAssertEqual(bench.model.commandCount, commandsAfterDiscovery)

    let beforeLimits = bench.model.commandCount
    try performance.setLimits(domain: 0, PerformanceLimits(lower: 100, upper: 200)).get()
    XCTAssertEqual(bench.model.commandCount, beforeLimits + 1)
    XCTAssertEqual(bench.model.commands(since: beforeLimits).map { $0.message }, [0x5])
    XCTAssertEqual(
      bench.model.commandParameters(since: beforeLimits).first, [0, 200, 100])
    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: 100, upper: 200))
    XCTAssertEqual(bench.model.commandCount, beforeLimits + 2)
    XCTAssertEqual(bench.model.commands(since: beforeLimits + 1).map { $0.message }, [0x6])
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Fastchannel descriptions are only addresses. When this composition
  /// cannot map that memory, the operations keep their exact command form
  /// even though the platform continues to advertise the channels.
  func testUnmappedFastchannelsFallBackToCommands() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.fastchannelsUnmapped = true
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    let commands = bench.model.commandCount
    let fastAccesses = bench.model.fastChannelAccesses
    try performance.setLevel(domain: 0, level: 400).get()
    XCTAssertEqual(bench.model.commandCount, commands + 1)
    XCTAssertEqual(bench.model.commands(since: commands).map { $0.message }, [0x7])
    XCTAssertEqual(bench.model.commandParameters(since: commands).first, [0, 400])
    XCTAssertEqual(try performance.level(domain: 0).get(), 400)
    XCTAssertEqual(bench.model.commandCount, commands + 2)
    XCTAssertEqual(bench.model.commands(since: commands + 1).map { $0.message }, [0x8])
    XCTAssertEqual(bench.model.fastChannelAccesses, fastAccesses)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Without a doorbell the platform is the polling form: input memory is
  /// exact immediately, while the model applies it when platform time
  /// advances. The driver still performs no command transaction.
  func testPolledFastchannelsApplyWhenPlatformTimeAdvances() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.performanceDomains[0].fastchannelDoorbell = false
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance

    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    let commands = bench.model.commandCount
    try performance.setLevel(domain: 0, level: 400).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 100)
    bench.model.advance(nanoseconds: 1)
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 400)
    XCTAssertEqual(try performance.level(domain: 0).get(), 400)
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// A described fastchannel has one exact size. Enlarging it is not a
  /// harmless transport quirk the driver can ignore: contradictory
  /// successful discovery evidence is malformed firmware evidence.
  func testMalformedFastchannelSizeIsHardwareEvidence() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.malformedFastchannelSizes = true
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.performance.level(domain: 0)))
  }

  /// Fastchannel rate-limit evidence has twelve reserved upper bits. They
  /// are not platform policy the driver may overlook: successful describe
  /// evidence carrying one is malformed hardware behavior.
  func testMalformedFastchannelRateLimitIsHardwareEvidence() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.malformedFastchannelRateLimits = true
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.performance.level(domain: 0)))
  }

  /// Doorbell masks are exact width evidence. A preserve bit outside the
  /// described 32-bit doorbell cannot be carried by the one access the
  /// description permits, so it is malformed hardware evidence rather than
  /// silently truncated.
  func testDoorbellMaskOutsideItsWidthIsHardwareEvidence() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.malformedFastchannelDoorbells = true
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.performance.level(domain: 0)))
  }

  /// Level and limit reads must always be available without a doorbell
  /// trigger. A description that gives one of those read channels a
  /// doorbell is malformed firmware evidence rather than a trigger the
  /// driver can invent a completion rule around.
  func testDoorbellOnAReadFastchannelIsHardwareEvidence() async throws {
    var configuration = board()
    configuration.performanceDomains[0].fastchannels = true
    configuration.malformedFastchannelGetDoorbells = true
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.performance.level(domain: 0)))
  }

  /// Version 2's powercap cap and power-averaging interval are each one
  /// exact word in fastchannel memory. Once described, operations use no
  /// command transaction; the capping interval is the same PAI in both
  /// directions.
  func testVersion2PowercapFastchannelsCarryCapAndInterval() async throws {
    var configuration = board()
    var domain = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    domain.fastchannels = true
    configuration.powercapDomains = [domain]
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)

    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    let commands = bench.model.commandCount
    var accesses = bench.model.fastChannelAccesses

    try powercaps.setCap(domain: 0, cap: 1_000_000).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 2
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.powercapDomains[0].cap, 1_000_000)

    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 1_000_000)
    XCTAssertEqual(bench.model.commandCount, commands)
    accesses += 1
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)

    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 100_000)
    accesses += 1
    try powercaps.setCappingAveragingInterval(domain: 0, microseconds: 250_000).get()
    accesses += 2
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 250_000)
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 250_000)
    accesses += 2
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000", "pai 250000"])
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Version 3's powercap fastchannels are unique for domain, concurrent
  /// power limit and message. CAP/CAI use their CPL selector, MAI and the
  /// power measurement use the protocol's required zero selector, and the
  /// measurements fastchannel carries power alone while the family reads
  /// MAI from its own exact channel.
  func testVersion3PowercapFastchannelsAreCplAndMessageSpecific() async throws {
    var configuration = board()
    configuration.powercapVersion = 0x3_0000
    var domain = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    domain.fastchannels = true
    domain.power = 900_000
    domain.limits[0].minimumCai = 50_000
    domain.limits[0].maximumCai = 500_000
    var short = SimulatedSCMIPowercapLimit(name: "CPL1", cap: 1_500_000, cai: 5_000)
    short.maximumCai = 10_000
    domain.limits.append(short)
    configuration.powercapDomains = [domain]
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)

    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    XCTAssertEqual(try powercaps.cap(domain: 0, limit: 1).get(), 1_500_000)
    let descriptions = zip(bench.model.commands(), bench.model.commandParameters())
      .filter { $0.0.0 == 0x18 && $0.0.1 == 0xc }
      .map { $0.1 }
    let expectedDescriptions: [[UInt32]] = [
      [0, 0x4, 0], [0, 0x5, 0], [0, 0x6, 0], [0, 0x7, 0], [0, 0x9, 0], [0, 0xe, 0],
      [0, 0xf, 0], [0, 0x4, 1], [0, 0x5, 1], [0, 0xe, 1], [0, 0xf, 1],
    ]
    for parameters in expectedDescriptions {
      XCTAssertTrue(descriptions.contains(parameters), "missing fastchannel description \(parameters)")
    }
    let commands = bench.model.commandCount
    var accesses = bench.model.fastChannelAccesses

    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    accesses += 1
    XCTAssertEqual(try powercaps.cap(domain: 0, limit: 1).get(), 1_500_000)
    accesses += 1

    try powercaps.setCap(domain: 0, limit: 1, cap: 1_000_000).get()
    accesses += 2
    XCTAssertEqual(try powercaps.cap(domain: 0, limit: 1).get(), 1_000_000)
    accesses += 1
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    accesses += 1

    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 100_000)
    accesses += 1
    try powercaps.setMeasurementAveragingInterval(domain: 0, microseconds: 250_000).get()
    accesses += 2

    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0, limit: 1).get(), 5_000)
    accesses += 1
    try powercaps.setCappingAveragingInterval(domain: 0, limit: 1, microseconds: 8_000).get()
    accesses += 2
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0, limit: 1).get(), 8_000)
    accesses += 1
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 100_000)
    accesses += 1

    let measurements = try powercaps.measurements(domain: 0).get()
    XCTAssertEqual(measurements.power, 900_000)
    XCTAssertEqual(measurements.averagingIntervalMicroseconds, 250_000)
    // The measurements doorbell is the legal request trigger, then power
    // and MAI are one payload word each.
    accesses += 3
    bench.model.change { $0.powercapDomains[0].power = 800_000 }
    let changed = try powercaps.measurements(domain: 0).get()
    XCTAssertEqual(changed.power, 800_000)
    XCTAssertEqual(changed.averagingIntervalMicroseconds, 250_000)
    accesses += 3

    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.fastChannelAccesses, accesses)
    XCTAssertEqual(bench.model.powercapDomains[0].limits[0].cap, 2_000_000)
    XCTAssertEqual(bench.model.powercapDomains[0].limits[1].cap, 1_000_000)
    XCTAssertEqual(bench.model.powercapDomains[0].limits[0].cai, 100_000)
    XCTAssertEqual(bench.model.powercapDomains[0].limits[1].cai, 8_000)
    XCTAssertEqual(
      bench.model.powercapDomains[0].history,
      ["cpl1 cap 1000000", "mai 250000", "cpl1 cai 8000"])
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Cap, MAI and CAI reads have the protocol's no-doorbell rule even in
  /// version 3; measured power is the lone read whose doorbell is legal.
  func testDoorbellOnAPowercapValueReadIsHardwareEvidence() async throws {
    var configuration = board()
    configuration.powercapVersion = 0x3_0000
    var domain = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    domain.fastchannels = true
    configuration.powercapDomains = [domain]
    configuration.malformedFastchannelGetDoorbells = true
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertTrue(isHardware(powercaps.cap(domain: 0)))
  }

  /// Version-3 powercap polling fastchannels have the same transport rule
  /// as performance: the input words are exact immediately, while a
  /// platform without doorbells applies them when it next polls.
  func testPolledVersion3PowercapFastchannelsApplyWhenTimeAdvances() async throws {
    var configuration = board()
    configuration.powercapVersion = 0x3_0000
    var domain = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    domain.fastchannels = true
    domain.fastchannelDoorbell = false
    configuration.powercapDomains = [domain]
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)

    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    let commands = bench.model.commandCount
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()
    try powercaps.setMeasurementAveragingInterval(domain: 0, microseconds: 250_000).get()
    try powercaps.setCappingAveragingInterval(domain: 0, microseconds: 300_000).get()
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.powercapDomains[0].cap, 2_000_000)
    XCTAssertEqual(bench.model.powercapDomains[0].mai, 100_000)
    XCTAssertEqual(bench.model.powercapDomains[0].limits[0].cai, 100_000)

    bench.model.advance(nanoseconds: 1)
    XCTAssertEqual(bench.model.powercapDomains[0].cap, 1_000_000)
    XCTAssertEqual(bench.model.powercapDomains[0].mai, 250_000)
    XCTAssertEqual(bench.model.powercapDomains[0].limits[0].cai, 300_000)
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 1_000_000)
    XCTAssertEqual(try powercaps.measurementAveragingInterval(domain: 0).get(), 250_000)
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 300_000)
    XCTAssertEqual(bench.model.commandCount, commands)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// Fastchannel evidence remains per message in version 3. If CAI has no
  /// fastchannel evidence, it keeps its exact command parameters while
  /// other powercap operations still use memory.
  func testVersion3PowercapFastchannelsFallBackPerMessage() async throws {
    var configuration = board()
    configuration.powercapVersion = 0x3_0000
    var domain = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    domain.fastchannels = true
    domain.fastchannelMessages = [0x4, 0x5, 0x6, 0x7, 0x9]
    configuration.powercapDomains = [domain]
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)

    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    let commands = bench.model.commandCount
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    XCTAssertEqual(bench.model.commandCount, commands)

    let beforeCai = bench.model.commandCount
    XCTAssertEqual(try powercaps.cappingAveragingInterval(domain: 0).get(), 100_000)
    XCTAssertEqual(bench.model.commandCount, beforeCai + 1)
    XCTAssertEqual(bench.model.commands(since: beforeCai).map { $0.message }, [0xe])
    XCTAssertEqual(bench.model.commandParameters(since: beforeCai).first, [0, 0])
    try powercaps.setCappingAveragingInterval(domain: 0, microseconds: 250_000).get()
    XCTAssertEqual(bench.model.commandCount, beforeCai + 2)
    XCTAssertEqual(bench.model.commands(since: beforeCai + 1).map { $0.message }, [0xf])
    XCTAssertEqual(bench.model.commandParameters(since: beforeCai + 1).first, [0, 0, 250_000, 0])
    XCTAssertEqual(bench.model.findings, [])
  }
}
