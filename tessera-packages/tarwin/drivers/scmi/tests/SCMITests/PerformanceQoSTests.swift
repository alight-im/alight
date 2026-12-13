import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Performance protocol 4.1 quality-of-service controls: their immutable
/// type, subtype, topology and range evidence is discovered once, values
/// cross the exact descriptor and reset-scope wire, asynchronous completion
/// is the delayed response, and a QoS-only domain has no invented pace.
final class PerformanceQoSTests: XCTestCase {
  private func qosBoard(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    configuration.performanceVersion = 0x4_0001
    configuration.hasEventChannel = true

    func priority(value: UInt32, defaultValue: UInt32) -> SimulatedSCMIPerformanceQoS {
      SimulatedSCMIPerformanceQoS(
        type: .relativePriority, subtype: .boost, attribute: 8, name: "boost-priority",
        value: value, defaultValue: defaultValue)
    }

    var root = SimulatedSCMIPerformanceDomain(name: "soc-qos-root", levels: [], currentLevel: 0)
    root.qosOnly = true
    root.canSetLevel = false
    root.canSetLimits = false
    root.qosCapabilities = [priority(value: 8, defaultValue: 8)]
    configuration.performanceDomains.append(root)

    configuration.performanceDomains[0].qosParentID = 2
    configuration.performanceDomains[0].asynchronousQoS = true
    configuration.performanceDomains[0].canReduceSustainedLevel = true
    configuration.performanceDomains[0].autonomousPerformance = true
    configuration.performanceDomains[0].guaranteedPerformanceLevel = 200
    configuration.performanceDomains[0].qosCapabilities = [
      priority(value: 2, defaultValue: 1),
      SimulatedSCMIPerformanceQoS(
        type: .proportionalPriority, subtype: .throttle, attribute: 100,
        name: "proportional-throttle", value: 10, defaultValue: 5),
      SimulatedSCMIPerformanceQoS(
        type: .efficiencyDefinedPerformance, subtype: .efficiencyDefinedPerformance8Bit,
        attribute: 255, name: "edp", value: 80, defaultValue: 100),
      SimulatedSCMIPerformanceQoS(
        type: .efficiencyDefinedPerformance, subtype: .oem(4), attribute: 1_000,
        name: "wide-edp", value: 900, defaultValue: 900),
      SimulatedSCMIPerformanceQoS(
        type: .operationalMode, attribute: 3, name: "operating-mode", value: 1, defaultValue: 0),
      SimulatedSCMIPerformanceQoS(
        type: .oem(3), subtype: .oem(2), attribute: 77, name: "vendor-control",
        value: 44, defaultValue: 4),
    ]
    configuration.performanceDomains[1].qosParentID = 2
    configuration.performanceDomains[1].qosCapabilities = [priority(value: 6, defaultValue: 3)]
    configure(&configuration)
    return configuration
  }

  private func started(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    let bench = Bench(qosBoard(configure))
    try await bench.start().get()
    return bench
  }

  private func control(
    _ description: PerformanceDomainDescription, type: PerformanceQoSType,
    subtype: PerformanceQoSSubtype
  ) -> PerformanceQoSCapabilityDescription {
    description.qosCapabilities.first {
      $0.capability.type == type && $0.capability.subtype == subtype
    }!
  }

  func testQoSDiscoveryDescribesTypesSubtypesTopologyAndDomainEvidence() async throws {
    let bench = try await started()
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()

    XCTAssertEqual(described.guaranteedPerformanceLevel, 200)
    XCTAssertEqual(described.qosParent, 2)
    XCTAssertFalse(described.qosOnly)
    XCTAssertTrue(described.autonomousPerformance)
    XCTAssertTrue(described.canReduceSustainedPerformance)
    XCTAssertEqual(described.qosCapabilities.count, 6)
    XCTAssertEqual(
      control(described, type: .relativePriority, subtype: .boost).name, "boost-priority")
    XCTAssertEqual(
      control(described, type: .proportionalPriority, subtype: .throttle).maximumValue, 100)
    XCTAssertEqual(
      control(
        described, type: .efficiencyDefinedPerformance,
        subtype: .efficiencyDefinedPerformance8Bit
      ).maximumValue, 255)
    XCTAssertEqual(
      control(described, type: .efficiencyDefinedPerformance, subtype: .oem(4)).maximumValue,
      1_000)
    XCTAssertEqual(control(described, type: .operationalMode, subtype: .none).maximumValue, 3)
    XCTAssertEqual(control(described, type: .oem(3), subtype: .oem(2)).attribute, 77)

    let root = try performance.describe(domain: 2).get()
    XCTAssertTrue(root.qosOnly)
    XCTAssertEqual(root.levels, [])
    XCTAssertNil(root.qosParent)
    XCTAssertEqual(root.qosCapabilities.count, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSiblingPriorityMaximumsAreTopologyEvidence() async throws {
    let bench = try await started { configuration in
      configuration.performanceDomains[1].qosCapabilities[0].attribute = 7
    }
    let performance = try bench.performance

    XCTAssertEqual(try performance.describe(domain: 0).get().qosCapabilities[0].attribute, 8)
    XCTAssertTrue(isHardware(performance.describe(domain: 1)))
  }

  func testAnArchitectedSubtypeOutsideItsTypeAssociationIsFirmwareEvidence() async throws {
    let bench = try await started { configuration in
      configuration.performanceDomains[0].qosCapabilities[0].type = .operationalMode
    }
    XCTAssertTrue(isHardware(try bench.performance.describe(domain: 0)))
  }

  func testAnImpossibleEfficiencyDefinedPerformanceCeilingIsFirmwareEvidence() async throws {
    let bench = try await started { configuration in
      configuration.performanceDomains[0].qosCapabilities[2].attribute = 254
    }
    XCTAssertTrue(isHardware(try bench.performance.describe(domain: 0)))
  }

  func testAGuaranteedLevelOutsideItsPerformanceEvidenceIsFirmwareEvidence() async throws {
    let below = try await started { configuration in
      configuration.performanceDomains[0].guaranteedPerformanceLevel = 50
    }
    XCTAssertTrue(isHardware(try below.performance.describe(domain: 0)))

    let above = try await started { configuration in
      configuration.performanceDomains[0].guaranteedPerformanceLevel = 300
    }
    XCTAssertTrue(isHardware(try above.performance.describe(domain: 0)))
  }

  func testAQoSParentIsTopologyEvidenceOnlyWhenQoSExists() async throws {
    let invalid = try await started { configuration in
      configuration.performanceDomains[0].qosParentID = 99
    }
    XCTAssertTrue(isHardware(try invalid.performance.describe(domain: 0)))

    let ignored = try await started { configuration in
      configuration.performanceDomains[0].qosCapabilities = []
      configuration.performanceDomains[0].qosParentID = 99
    }
    let described = try ignored.performance.describe(domain: 0).get()
    XCTAssertNil(described.qosParent)
    XCTAssertEqual(described.qosCapabilities, [])
  }

  func testNoSubtypeAndSingleBitDescriptorsDecodeAsWireCapabilities() {
    let mode = PerformanceQoSCapability(type: .operationalMode, subtype: .none)
    XCTAssertNotNil(mode)
    XCTAssertEqual(mode.flatMap { PerformanceQoSCapability(descriptor: $0.descriptor) }, mode)
    let boost = PerformanceQoSCapability(type: .relativePriority, subtype: .boost)
    XCTAssertNotNil(boost)
    XCTAssertEqual(boost.flatMap { PerformanceQoSCapability(descriptor: $0.descriptor) }, boost)
    if let boost {
      XCTAssertNil(PerformanceQoSCapability(descriptor: boost.descriptor | 2))
    }
  }

  func testQoSOnlyDomainHasNoInventedLevelOrLimits() async throws {
    let bench = try await started()
    let performance = try bench.performance
    _ = try performance.describe(domain: 2).get()
    let before = bench.model.commandCount
    XCTAssertTrue(isUnsupported(performance.level(domain: 2)))
    XCTAssertTrue(isUnsupported(performance.setLevel(domain: 2, level: 0)))
    XCTAssertTrue(isUnsupported(performance.limits(domain: 2)))
    XCTAssertTrue(
      isUnsupported(performance.setLimits(domain: 2, PerformanceLimits(lower: nil, upper: nil))))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPerformanceAttributesWithExtraWireValuesAreFirmwareEvidence() async throws {
    let bench = try await started()
    let performance = try bench.performance
    bench.model.inject(.length(56))
    XCTAssertTrue(isHardware(performance.describe(domain: 0)))
  }

  func testAnInForceQoSValueOutsideItsRangeIsFirmwareEvidence() async throws {
    for fastchannels in [false, true] {
      for value: UInt32 in [9, .max] {
        let bench = try await started { configuration in
          configuration.performanceDomains[0].fastchannels = fastchannels
          configuration.performanceDomains[0].qosCapabilities[0].value = value
        }
        let performance = try bench.performance
        let described = try performance.describe(domain: 0).get()
        let boost = control(described, type: .relativePriority, subtype: .boost).capability
        XCTAssertTrue(isHardware(performance.qosConfiguration(domain: 0, capability: boost)))
      }
    }
  }

  func testAQoSReadWithExtraWireValuesIsFirmwareEvidence() async throws {
    let bench = try await started()
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability
    bench.model.inject(.length(16))
    XCTAssertTrue(isHardware(performance.qosConfiguration(domain: 0, capability: boost)))
  }

  func testQoSConfigurationIsSetClampedReadAndReset() async throws {
    let bench = try await started()
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost)

    try performance.setQoSConfiguration(
      domain: 0, capability: boost.capability, value: 12).get()
    // The platform reduces a priority above its finite maximum rather than
    // refusing it; the completion and the following read agree on 8.
    XCTAssertEqual(
      try performance.qosConfiguration(domain: 0, capability: boost.capability).get(), 8)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 8)

    let wideEDP = control(
      described, type: .efficiencyDefinedPerformance, subtype: .oem(4)).capability
    try performance.setQoSConfiguration(domain: 0, capability: wideEDP, value: 1_000).get()
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: wideEDP).get(), 1_000)

    try performance.resetQoSConfiguration(
      domain: 0, capability: boost.capability, scope: .domain).get()
    XCTAssertEqual(
      try performance.qosConfiguration(domain: 0, capability: boost.capability).get(), 1)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testArchitectedReservedAndOutOfRangeValuesAreRefusedBeforeThePlatform() async throws {
    let bench = try await started()
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability
    let proportional = control(
      described, type: .proportionalPriority, subtype: .throttle).capability
    let edp = control(
      described, type: .efficiencyDefinedPerformance,
      subtype: .efficiencyDefinedPerformance8Bit).capability
    let wideEDP = control(
      described, type: .efficiencyDefinedPerformance, subtype: .oem(4)).capability
    let mode = control(described, type: .operationalMode, subtype: .none).capability

    let before = bench.model.commandCount
    XCTAssertTrue(
      isInvalid(performance.setQoSConfiguration(domain: 0, capability: boost, value: .max)))
    XCTAssertTrue(
      isInvalid(performance.setQoSConfiguration(domain: 0, capability: proportional, value: 0)))
    XCTAssertTrue(
      isInvalid(performance.setQoSConfiguration(domain: 0, capability: edp, value: 256)))
    XCTAssertTrue(
      isInvalid(performance.setQoSConfiguration(domain: 0, capability: wideEDP, value: 1_001)))
    XCTAssertTrue(isInvalid(performance.setQoSConfiguration(domain: 0, capability: mode, value: 4)))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSynchronousSetAnswersWithExtraWireValuesAreFirmwareEvidence() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability

    bench.model.inject(.length(12))
    XCTAssertTrue(
      isHardware(performance.setQoSConfiguration(domain: 0, capability: boost, value: 6)))
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 6)

    bench.model.inject(.length(12))
    XCTAssertTrue(isHardware(performance.reduceSustainedLevel(domain: 0, level: 100)))
    XCTAssertEqual(bench.model.performanceDomains[0].reducedSustainedPerformanceLevel, 100)
  }

  func testOperationalPerformanceAnswersWithExtraWireValuesAreFirmwareEvidence() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    let performance = try bench.performance
    _ = try performance.describe(domain: 0).get()

    bench.model.inject(.length(12))
    XCTAssertTrue(isHardware(performance.setLevel(domain: 0, level: 100)))
    bench.model.inject(.length(16))
    XCTAssertTrue(isHardware(performance.level(domain: 0)))
    bench.model.inject(.length(12))
    XCTAssertTrue(
      isHardware(performance.setLimits(domain: 0, PerformanceLimits(lower: 100, upper: 400))))
    bench.model.inject(.length(20))
    XCTAssertTrue(isHardware(performance.limits(domain: 0)))
  }

  func testAsynchronousConfigurationCompletesThroughTheEventLane() async throws {
    let bench = try await started()
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability

    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 6).get()
    XCTAssertEqual(
      bench.model.commandParameters().last, [0, boost.descriptor, 2, 6])
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.eventInterrupts, 1)
    XCTAssertEqual(
      try performance.qosConfiguration(domain: 0, capability: boost).get(), 6)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 6)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousConfigurationFallsBackWithoutTheEventLane() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability

    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 6).get()
    XCTAssertEqual(
      bench.model.commandParameters().last, [0, boost.descriptor, 0, 6])
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 6)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousConfigurationFallsBackWhenTheEventLaneCannotCarryIt() async throws {
    for (bytes, asynchronous) in [(UInt64(44), false), (UInt64(48), true)] {
      let bench = try await started { $0.eventAreaBytes = bytes }
      let performance = try bench.performance
      let described = try performance.describe(domain: 0).get()
      let boost = control(described, type: .relativePriority, subtype: .boost).capability

      try performance.setQoSConfiguration(domain: 0, capability: boost, value: 6).get()
      XCTAssertEqual(
        bench.model.commandParameters().last,
        [0, boost.descriptor, asynchronous ? UInt32(2) : 0, 6])
      XCTAssertEqual(bench.model.delayedResponses, asynchronous ? 1 : 0)
      XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 6)
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testMalformedAsynchronousCompletionIsHardwareEvidence() async throws {
    for fault in [SimulatedSCMIFault.delayedOtherToken, .delayedShort] {
      let bench = try await started()
      bench.model.inject(fault)
      let performance = try bench.performance
      let described = try performance.describe(domain: 0).get()
      let boost = control(described, type: .relativePriority, subtype: .boost).capability

      XCTAssertTrue(
        isHardware(performance.setQoSConfiguration(domain: 0, capability: boost, value: 6)))
      // The wire evidence is malformed, but the accepted platform operation
      // itself is not rolled back by that evidence.
      XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 6)
    }
  }

  func testAsynchronousCompletionMustRepeatTheExactAcceptedOperation() async throws {
    for corrupted in 0..<5 {
      let bench = try await started()
      let performance = try bench.performance
      let described = try performance.describe(domain: 0).get()
      let boost = control(described, type: .relativePriority, subtype: .boost).capability
      let wrongDescriptor = (UInt32(1) << 17) | 1
      let payloads: [[UInt32]] = [
        [0, 1, boost.descriptor, 0, 6],
        [0, 0, wrongDescriptor, 0, 6],
        [0, 0, boost.descriptor, 2, 6],
        [0, 0, boost.descriptor, 0, 9],
        [0, 0, boost.descriptor, 0, 6, 0],
      ]
      bench.model.inject(.delayedPayload(payloads[corrupted]))

      XCTAssertTrue(
        isHardware(performance.setQoSConfiguration(domain: 0, capability: boost, value: 6)))
      XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 6)
    }
  }

  func testFailedAsynchronousConfigurationDoesNotChangeTheValue() async throws {
    let bench = try await started()
    bench.model.inject(.delayedStatus(-3))
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability

    XCTAssertTrue(
      isInvalid(performance.setQoSConfiguration(domain: 0, capability: boost, value: 6)))
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousResetPublishesItsResultToTheQoSFastchannel() async throws {
    let bench = try await started { configuration in
      configuration.performanceDomains[0].fastchannels = true
    }
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability

    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 2)
    try performance.resetQoSConfiguration(domain: 0, capability: boost, scope: .domain).get()
    XCTAssertEqual(try performance.qosConfiguration(domain: 0, capability: boost).get(), 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAResetCompletionValueIsIgnoredExactlyAsTheWireDefines() async throws {
    let bench = try await started()
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    let boost = control(described, type: .relativePriority, subtype: .boost).capability
    bench.model.inject(.delayedPayload([0, 0, boost.descriptor, 4, 999]))

    try performance.resetQoSConfiguration(domain: 0, capability: boost, scope: .domain).get()
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSiblingAndPlatformResetsReachTheirExactScopes() async throws {
    let bench = try await started()
    let performance = try bench.performance
    let rootDescription = try performance.describe(domain: 2).get()
    let boost = rootDescription.qosCapabilities[0].capability
    let domainDescription = try performance.describe(domain: 0).get()
    let edp = control(
      domainDescription, type: .efficiencyDefinedPerformance,
      subtype: .efficiencyDefinedPerformance8Bit).capability

    try performance.setQoSConfiguration(domain: 0, capability: edp, value: 70).get()
    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 7).get()
    try performance.setQoSConfiguration(domain: 1, capability: boost, value: 5).get()
    try performance.resetQoSConfiguration(domain: 0, capability: boost, scope: .siblings).get()
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 1)
    XCTAssertEqual(bench.model.performanceDomains[1].qosCapabilities[0].value, 3)
    XCTAssertEqual(bench.model.performanceDomains[2].qosCapabilities[0].value, 8)

    try performance.setQoSConfiguration(domain: 0, capability: boost, value: 7).get()
    try performance.resetQoSConfiguration(domain: 0, capability: boost, scope: .platform).get()
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[0].value, 1)
    XCTAssertEqual(bench.model.performanceDomains[1].qosCapabilities[0].value, 3)
    XCTAssertEqual(bench.model.performanceDomains[2].qosCapabilities[0].value, 8)
    XCTAssertEqual(bench.model.performanceDomains[0].qosCapabilities[2].value, 70)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testNoParentIsNotASharedParentForSiblingReset() async throws {
    let bench = try await started { configuration in
      var otherRoot = SimulatedSCMIPerformanceDomain(
        name: "other-qos-root", levels: [], currentLevel: 0)
      otherRoot.qosOnly = true
      otherRoot.qosCapabilities = [
        SimulatedSCMIPerformanceQoS(
          type: .relativePriority, subtype: .boost, attribute: 8, name: "other-boost",
          value: 2, defaultValue: 2)
      ]
      configuration.performanceDomains.append(otherRoot)
    }
    let performance = try bench.performance
    let boost = try performance.describe(domain: 2).get().qosCapabilities[0].capability

    try performance.setQoSConfiguration(domain: 2, capability: boost, value: 6).get()
    try performance.setQoSConfiguration(domain: 3, capability: boost, value: 7).get()
    try performance.resetQoSConfiguration(domain: 2, capability: boost, scope: .siblings).get()
    XCTAssertEqual(bench.model.performanceDomains[2].qosCapabilities[0].value, 8)
    XCTAssertEqual(bench.model.performanceDomains[3].qosCapabilities[0].value, 7)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAutonomousLevelAndSustainedReductionUseTheirExactSemantics() async throws {
    let bench = try await started()
    let performance = try bench.performance

    try performance.setLevel(domain: 0, level: 0).get()
    XCTAssertEqual(try performance.level(domain: 0).get(), 200)
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 200)

    // On a non-indexed domain without autonomous control the same wire
    // zero is an accepted no-op rather than a level-table lookup failure.
    try performance.setLevel(domain: 1, level: 0).get()
    XCTAssertEqual(try performance.level(domain: 1).get(), 50)
    XCTAssertEqual(bench.model.performanceDomains[1].currentLevel, 50)

    try performance.reduceSustainedLevel(domain: 0, level: 100).get()
    XCTAssertEqual(bench.model.performanceDomains[0].reducedSustainedPerformanceLevel, 100)
    // Reduction does not rewrite the platform-specified attribute, so the
    // agent can revert up to that original ceiling but never beyond it.
    XCTAssertEqual(bench.model.performanceDomains[0].sustainedPerformanceLevel, 200)
    try performance.reduceSustainedLevel(domain: 0, level: 200).get()
    XCTAssertEqual(bench.model.performanceDomains[0].reducedSustainedPerformanceLevel, 200)
    let before = bench.model.commandCount
    XCTAssertTrue(isInvalid(performance.reduceSustainedLevel(domain: 0, level: 400)))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAVersion40PlatformKeepsQoSControlsAbsent() async throws {
    let bench = try await started { $0.performanceVersion = 0x4_0000 }
    let described = try bench.performance.describe(domain: 0).get()
    XCTAssertEqual(described.qosCapabilities, [])
    XCTAssertNil(described.guaranteedPerformanceLevel)
    XCTAssertFalse(described.autonomousPerformance)
    XCTAssertFalse(described.canReduceSustainedPerformance)
    XCTAssertEqual(bench.model.findings, [])
  }
}
