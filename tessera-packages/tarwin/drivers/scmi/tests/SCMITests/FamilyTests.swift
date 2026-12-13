import PlatformServices
import SCMI
import SCMISimulation
import TarwinDeviceKit
import XCTest

/// The five families on the model: what the manager asks is what the
/// platform does, and what the platform says is what the manager hears.
final class FamilyTests: XCTestCase {
  private func startedPinBench(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    var configuration = board()
    configure(&configuration)
    let bench = Bench(configuration)
    bench.environment.pinDescription = SCMIPinControlDescription(states: [
      SCMIPinControlStateDescription(
        name: "uart-default", firmwareHandle: 0x81, groups: ["uart-pins"], function: "uart",
        configuration: PinConfiguration(bias: .pullUp, driveStrength: 5)),
      SCMIPinControlStateDescription(
        name: "spare-default", firmwareHandle: 0x82,
        pins: ["the-pin-the-spare-signal-uses"], function: "spare-signal-function",
        configuration: PinConfiguration(lowPowerMode: 2)),
      SCMIPinControlStateDescription(
        name: "uart-sleep", firmwareHandle: 0x83, groups: ["uart-pins"], function: "uart",
        configuration: PinConfiguration(bias: .pullDown, lowPowerMode: 1)),
    ])
    try await bench.start().get()
    return bench
  }

  func testPinsStatesAndConfigurationAreDescribedAndChanged() async throws {
    let bench = try await startedPinBench()
    let pins = try bench.pins
    XCTAssertEqual(pins.pinCount, 3)
    XCTAssertEqual(pins.stateCount, 3)
    XCTAssertEqual(try pins.describe(pin: 2).get().name, "the-pin-the-spare-signal-uses")
    XCTAssertEqual(try pins.state(firmwareHandle: 0x81).get(), 0)
    XCTAssertEqual(
      try pins.describe(state: 0).get(),
      PinStateDescription(
        name: "uart-default", firmwareHandle: 0x81, pins: [0, 1],
        configuration: PinConfiguration(bias: .pullUp, driveStrength: 5)))

    XCTAssertEqual(try pins.multiplexer(pin: 0).get(), 0xffff_ffff)
    XCTAssertEqual(
      try pins.configuration(pin: 0).get(),
      PinConfiguration(bias: .pullUp, driveStrength: 3))
    try pins.configure(
      pin: 1,
      PinConfiguration(bias: .pullDown, inputSchmitt: true, driveStrength: 7, slewRate: 2)
    ).get()
    XCTAssertEqual(
      try pins.configuration(pin: 1).get(),
      PinConfiguration(bias: .pullDown, inputSchmitt: true, driveStrength: 7, slewRate: 2))
    XCTAssertEqual(bench.model.pins[1].configurations[6], 1)
    XCTAssertEqual(bench.model.pins[1].configurations[15], 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPinStatesSelectReplaceHoldAndReleaseTheirPins() async throws {
    // One association or configuration a message exercises both paginated
    // pin-control lists through the state transition.
    let bench = try await startedPinBench { $0.entriesPerAnswer = 1 }
    let pins = try bench.pins
    XCTAssertEqual(try pins.holder(pin: 0).get(), nil)
    try pins.select(state: 0, replacing: nil).get()
    XCTAssertEqual(try pins.holder(pin: 0).get(), 0)
    XCTAssertEqual(try pins.holder(pin: 1).get(), 0)
    XCTAssertEqual(try pins.multiplexer(pin: 0).get(), 0)
    XCTAssertEqual(
      try pins.configuration(pin: 1).get(),
      PinConfiguration(bias: .pullUp, driveStrength: 5))
    XCTAssertTrue(bench.model.pins[0].requested)
    XCTAssertTrue(bench.model.pins[1].requested)

    // Another user of the group's pins cannot take them, except as the
    // atomic replacement of the state that holds them.
    XCTAssertTrue(isInvalid(pins.select(state: 2, replacing: nil)))
    try pins.select(state: 2, replacing: 0).get()
    XCTAssertEqual(try pins.holder(pin: 0).get(), 2)
    XCTAssertTrue(isInvalid(pins.release(state: 0)))
    XCTAssertEqual(bench.model.pinGroups[0].configurations[6], 1)
    XCTAssertEqual(bench.model.pinGroups[0].configurations[16], 1)

    try pins.release(state: 2).get()
    XCTAssertEqual(try pins.holder(pin: 0).get(), nil)
    XCTAssertFalse(bench.model.pins[0].requested)
    XCTAssertFalse(bench.model.pins[1].requested)
    try pins.select(state: 1, replacing: nil).get()
    XCTAssertEqual(try pins.holder(pin: 2).get(), 1)
    XCTAssertEqual(try pins.multiplexer(pin: 2).get(), 1)
    XCTAssertEqual(bench.model.pins[2].configurations[16], 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testBatchedPinStatesOwnAndReleaseTheirCombinedPins() async throws {
    let bench = try await startedPinBench()
    let pins = try bench.pins

    // States zero and one are simultaneous firmware position entries on
    // disjoint pins. The batched operation owns both without treating one as
    // a replacement of the other.
    try pins.select(states: [0, 1], replacing: []).get()
    XCTAssertEqual(try pins.holder(pin: 0).get(), 0)
    XCTAssertEqual(try pins.holder(pin: 2).get(), 1)
    XCTAssertTrue(bench.model.pins[0].requested)
    XCTAssertTrue(bench.model.pins[2].requested)

    // The replacement set is the whole previous position. Pin 2, absent from
    // the new one, is released while the UART group moves directly to state 2.
    try pins.select(states: [2], replacing: [0, 1]).get()
    XCTAssertEqual(try pins.holder(pin: 0).get(), 2)
    XCTAssertNil(try pins.holder(pin: 2).get())
    XCTAssertTrue(bench.model.pins[0].requested)
    XCTAssertFalse(bench.model.pins[2].requested)

    try pins.select(states: [], replacing: [2]).get()
    XCTAssertNil(try pins.holder(pin: 0).get())
    XCTAssertFalse(bench.model.pins[0].requested)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testBatchedPinStatesRejectOverlappingTargetsBeforePlatformCommands() async throws {
    let bench = try await startedPinBench()
    let pins = try bench.pins
    let calls = bench.model.commandCount
    XCTAssertTrue(isInvalid(pins.select(states: [0, 2], replacing: [])))
    XCTAssertEqual(bench.model.commandCount, calls)
    XCTAssertFalse(bench.model.pins[0].requested)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPinOwnershipCommandsAreOptionalInThePlatform() async throws {
    let bench = try await startedPinBench { $0.ownsPinResources = false }
    try bench.pins.select(state: 0, replacing: nil).get()
    XCTAssertEqual(try bench.pins.holder(pin: 1).get(), 0)
    try bench.pins.release(state: 0).get()
    XCTAssertEqual(try bench.pins.holder(pin: 1).get(), nil)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPinStateReplacementCrossesGroupAndPinOwnership() async throws {
    var configuration = board()
    configuration.pinGroups.append(SimulatedSCMIPinGroup(name: "uart-tx-alone", pins: [1]))
    let bench = Bench(configuration)
    bench.environment.pinDescription = SCMIPinControlDescription(states: [
      SCMIPinControlStateDescription(name: "uart-pair", firmwareHandle: 0x91, groups: ["uart-pins"]),
      SCMIPinControlStateDescription(name: "uart-tx-pin", firmwareHandle: 0x92, pins: ["uart-tx"]),
      SCMIPinControlStateDescription(
        name: "uart-tx-group", firmwareHandle: 0x93, groups: ["uart-tx-alone"]),
    ])
    try await bench.start().get()
    let pins = try bench.pins
    try pins.select(state: 0, replacing: nil).get()
    XCTAssertTrue(bench.model.pins[0].requested)
    XCTAssertTrue(bench.model.pins[1].requested)

    // The pin the replacement keeps is never released; the pin it drops is.
    try pins.select(state: 1, replacing: 0).get()
    XCTAssertFalse(bench.model.pins[0].requested)
    XCTAssertTrue(bench.model.pins[1].requested)
    XCTAssertEqual(try pins.holder(pin: 1).get(), 1)

    // The opposite boundary crossing is the same ownership transfer.
    try pins.select(state: 2, replacing: 1).get()
    XCTAssertTrue(bench.model.pins[1].requested)
    XCTAssertEqual(try pins.holder(pin: 1).get(), 2)
    try pins.release(state: 2).get()
    XCTAssertFalse(bench.model.pins[1].requested)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testUnknownPinControlFirmwareNameRefusesStart() async throws {
    let bench = Bench()
    bench.environment.pinDescription = SCMIPinControlDescription(states: [
      SCMIPinControlStateDescription(name: "bad", firmwareHandle: 0xa1, pins: ["missing-pin"])
    ])
    let started = await bench.start()
    XCTAssertTrue(isInvalid(started))
  }

  func testDuplicatePlatformPinNamesAreHardwareEvidence() async throws {
    var configuration = board()
    configuration.pins[1].name = "uart-rx"
    let bench = Bench(configuration)
    bench.environment.pinDescription = SCMIPinControlDescription(states: [
      SCMIPinControlStateDescription(name: "uart", firmwareHandle: 0xa2, pins: ["uart-rx"])
    ])
    let started = await bench.start()
    XCTAssertTrue(isHardware(started))
  }

  func testClocksAreDescribedWithTheirNamesAndRates() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    XCTAssertEqual(clocks.clockCount, 3)
    XCTAssertEqual(
      try clocks.describe(clock: 0).get(),
      ClockDescription(name: "uart", rates: .discrete([1_843_200, 3_686_400, 7_372_800])))
    // A name longer than the attributes hold, and rates past 32 bits.
    XCTAssertEqual(
      try clocks.describe(clock: 1).get(),
      ClockDescription(
        name: "pll-of-the-display-pipeline",
        rates: .range(lowest: 25_000_000, highest: 6_000_000_000, step: 125_000)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClockEnableDelayIsDescribedOnlyWhenTheWireHasIt() async throws {
    var configuration = board()
    configuration.clocks[0].enableDelayMicroseconds = 120
    let bench = try await Bench.started(configuration)
    XCTAssertEqual(try bench.clocks.describe(clock: 0).get().enableDelayMicroseconds, 120)
    XCTAssertNil(try bench.clocks.describe(clock: 1).get().enableDelayMicroseconds)

    configuration = board()
    configuration.clockVersion = 0x1_0000
    configuration.clocks[0].enableDelayMicroseconds = 120
    let old = try await Bench.started(configuration)
    XCTAssertNil(try old.clocks.describe(clock: 0).get().enableDelayMicroseconds)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertEqual(old.model.findings, [])
  }

  func testReservedClockAttributeBitsAreMalformedEvidence() async throws {
    var configuration = board()
    configuration.clocks[0].attributeReservedBits = 1 << 2
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.clocks.describe(clock: 0)))
  }

  func testRestrictedClockPermissionsAreDiscoveredAndEnforced() async throws {
    var configuration = board()
    configuration.clocks[0].possibleParents = [1]
    configuration.clocks[0].parent = 1
    configuration.clocks[0].permissions = SimulatedSCMIClockPermissions(
      canSetEnabled: false, canSetRate: false, canSetParent: false)
    let bench = try await Bench.started(configuration)
    let clocks = try bench.clocks

    let description = try clocks.describe(clock: 0).get()
    XCTAssertEqual(
      description.permissions,
      ClockPermissions(canSetEnabled: false, canSetRate: false, canSetParent: false))
    let before = bench.model.commandCount
    XCTAssertTrue(isUnsupported(clocks.setEnabled(clock: 0, true)))
    XCTAssertTrue(isUnsupported(clocks.setRate(clock: 0, hertz: 1_843_200, rounding: .down)))
    XCTAssertTrue(isUnsupported(clocks.setParent(clock: 0, parent: 1)))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.clocks[0].history, [])
    // The restrictions are on control, not on the readings.
    XCTAssertEqual(try clocks.rate(clock: 0).get(), 1_843_200)
    XCTAssertEqual(try clocks.parent(clock: 0).get(), 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testReservedClockPermissionBitsAreMalformedEvidence() async throws {
    var configuration = board()
    configuration.clocks[0].permissions = SimulatedSCMIClockPermissions(
      canSetEnabled: true, canSetRate: true, canSetParent: true)
    configuration.clocks[0].permissionReservedBits = 1
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.clocks.describe(clock: 0)))
  }

  func testOnlyTheRestrictedClockSettingIsRefused() async throws {
    var configuration = board()
    configuration.clocks[0].permissions = SimulatedSCMIClockPermissions(
      canSetEnabled: true, canSetRate: false, canSetParent: true)
    let bench = try await Bench.started(configuration)
    let clocks = try bench.clocks

    XCTAssertTrue(isUnsupported(clocks.setRate(clock: 0, hertz: 3_686_400, rounding: .down)))
    try clocks.setEnabled(clock: 0, true).get()
    XCTAssertTrue(bench.model.clocks[0].enabled)
    XCTAssertEqual(bench.model.clocks[0].history, ["on"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClockParentTopologyIsDescribedReadAndSet() async throws {
    var configuration = board()
    configuration.entriesPerAnswer = 1
    configuration.clocks[0].possibleParents = [2, 1]
    configuration.clocks[0].parent = 2
    let bench = try await Bench.started(configuration)
    let clocks = try bench.clocks

    let discoveryStart = bench.model.commandCount
    let description = try clocks.describe(clock: 0).get()
    XCTAssertEqual(description.possibleParents, [1, 2])
    XCTAssertEqual(
      bench.model.commands(since: discoveryStart).map { $0.message },
      [0x3, 0x4, 0x4, 0x4, 0xc, 0xc])

    let operationStart = bench.model.commandCount
    XCTAssertEqual(try clocks.parent(clock: 0).get(), 2)
    try clocks.setParent(clock: 0, parent: 1).get()
    XCTAssertEqual(try clocks.parent(clock: 0).get(), 1)
    XCTAssertEqual(bench.model.clocks[0].parent, 1)
    XCTAssertEqual(bench.model.clocks[0].history, ["parent 1"])
    XCTAssertEqual(
      bench.model.commands(since: operationStart).map { $0.message }, [0xe, 0xd, 0xe])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClockParentsOutsideTheTopologyAreRefusedBeforeThePlatform() async throws {
    var configuration = board()
    configuration.clocks[0].possibleParents = [2, 1]
    configuration.clocks[0].parent = 2
    let bench = try await Bench.started(configuration)
    let clocks = try bench.clocks
    _ = try clocks.describe(clock: 0).get()

    let (_, cost) = try bench.commands {
      XCTAssertTrue(isInvalid(clocks.setParent(clock: 0, parent: 0)))
      XCTAssertTrue(isInvalid(clocks.setParent(clock: 0, parent: -1)))
    }
    XCTAssertEqual(cost, 0)
    XCTAssertEqual(bench.model.clocks[0].parent, 2)
    XCTAssertEqual(bench.model.clocks[0].history, [])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClocksWithoutTopologyDoNotOfferParentOperations() async throws {
    var configuration = board()
    configuration.clocks[0].possibleParents = []
    let bench = try await Bench.started(configuration)
    let clocks = try bench.clocks

    XCTAssertEqual(try clocks.describe(clock: 0).get().possibleParents, [])
    XCTAssertTrue(isUnsupported(clocks.parent(clock: 0)))
    XCTAssertTrue(isUnsupported(clocks.setParent(clock: 0, parent: 1)))
    XCTAssertEqual(try clocks.describe(clock: 1).get().possibleParents, nil)
    XCTAssertTrue(isUnsupported(clocks.parent(clock: 1)))
    XCTAssertTrue(isUnsupported(clocks.setParent(clock: 1, parent: 0)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testMalformedClockTopologyIsNotTakenAsEvidence() async throws {
    var configuration = board()
    configuration.clocks[0].possibleParents = [3]
    let outOfRange = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try outOfRange.clocks.describe(clock: 0)))

    configuration = board()
    configuration.clocks[0].possibleParents = [2]
    configuration.clocks[0].parent = 1
    let inconsistent = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try inconsistent.clocks.parent(clock: 0)))
    XCTAssertEqual(inconsistent.model.clocks[0].parent, 1)
  }

  func testClockDutyCycleIsReadAndSetWithoutChangingTheEnableState() async throws {
    var configuration = board()
    configuration.clocks[0].dutyCyclePercent = 50
    configuration.clocks[0].enabled = true
    let bench = try await Bench.started(configuration)
    let clocks = try bench.clocks

    let operationStart = bench.model.commandCount
    XCTAssertEqual(try clocks.dutyCycle(clock: 0).get(), 50)
    try clocks.setDutyCycle(clock: 0, percent: 75).get()
    XCTAssertEqual(try clocks.dutyCycle(clock: 0).get(), 75)
    XCTAssertEqual(bench.model.clocks[0].dutyCyclePercent, 75)
    XCTAssertTrue(bench.model.clocks[0].enabled)
    XCTAssertEqual(bench.model.clocks[0].history, ["duty 75"])
    XCTAssertEqual(
      bench.model.commands(since: operationStart).map { $0.message },
      [0x3, 0x4, 0xb, 0x7, 0xb])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClockDutyCycleRefusalsCostNoPlatformCommands() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    _ = try clocks.describe(clock: 0).get()

    let (_, cost) = try bench.commands {
      XCTAssertTrue(isUnsupported(clocks.dutyCycle(clock: 0)))
      XCTAssertTrue(isUnsupported(clocks.setDutyCycle(clock: 0, percent: 50)))
      XCTAssertTrue(isInvalid(clocks.setDutyCycle(clock: 0, percent: 101)))
    }
    XCTAssertEqual(cost, 0)
    XCTAssertEqual(bench.model.clocks[0].history, [])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAPlatformDutyCycleOutsideAPercentageIsHardwareEvidence() async throws {
    var configuration = board()
    configuration.clocks[0].dutyCyclePercent = 101
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.clocks.dutyCycle(clock: 0)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAListOfRatesLongerThanOneAnswerArrivesWhole() async throws {
    let rates = (1...700).map { UInt64($0) * 1_000_003 + UInt64($0) << 33 }
    for perAnswer in [nil, 1, 7] as [Int?] {
      var configuration = board()
      configuration.entriesPerAnswer = perAnswer
      configuration.clocks[0].rates = .discrete(rates)
      let bench = try await Bench.started(configuration)
      XCTAssertEqual(try bench.clocks.describe(clock: 0).get().rates, .discrete(rates))
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testAPlatformWithoutLongNamesGivesTheShortOnes() async throws {
    var configuration = board()
    configuration.clockVersion = 0x1_0000
    configuration.voltageVersion = 0x1_0000
    configuration.resetVersion = 0x1_0000
    configuration.powerVersion = 0x2_0000
    let bench = try await Bench.started(configuration)
    XCTAssertEqual(try bench.clocks.describe(clock: 1).get().name, "pll-of-the-disp")
    XCTAssertEqual(try bench.regulators.describe(regulator: 1).get().name, "panel-negative-")
    XCTAssertEqual(try bench.resets.describe(reset: 1).get().name, "the-reset-of-th")
    XCTAssertEqual(try bench.domains.describe(domain: 1).get().name, "the-video-decod")
    // The older protocols' commands are the ones sent.
    try bench.clocks.setEnabled(clock: 0, true).get()
    XCTAssertTrue(bench.model.clocks[0].enabled)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAClockIsEnabledDisabledAndGivenARate() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    XCTAssertEqual(try clocks.isEnabled(clock: 0).get(), false)
    try clocks.setEnabled(clock: 0, true).get()
    XCTAssertEqual(try clocks.isEnabled(clock: 0).get(), true)
    XCTAssertEqual(try clocks.rate(clock: 0).get(), 1_843_200)

    // A rate the clock does not have goes where the rounding says.
    XCTAssertEqual(
      try clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down).get(), 3_686_400)
    XCTAssertEqual(try clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .up).get(), 7_372_800)
    XCTAssertEqual(
      try clocks.setRate(clock: 0, hertz: 4_000_000, rounding: .closest).get(), 3_686_400)
    XCTAssertEqual(try clocks.rate(clock: 0).get(), 3_686_400)
    // Past 32 bits.
    XCTAssertEqual(
      try clocks.setRate(clock: 1, hertz: 5_000_000_001, rounding: .down).get(), 5_000_000_000)
    XCTAssertEqual(bench.model.clocks[1].hertz, 5_000_000_000)
    // No rate that way.
    XCTAssertTrue(isInvalid(clocks.setRate(clock: 0, hertz: 1000, rounding: .down)))
    XCTAssertEqual(try clocks.rate(clock: 0).get(), 3_686_400)

    try clocks.setEnabled(clock: 0, false).get()
    XCTAssertEqual(
      bench.model.clocks[0].history, ["on", "3686400 Hz", "7372800 Hz", "3686400 Hz", "off"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAClockSomethingElseChangedIsReadAsItIs() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    XCTAssertEqual(try clocks.isEnabled(clock: 2).get(), false)
    bench.model.change {
      $0.clocks[2].enabled = true
      $0.clocks[2].hertz = 1
    }
    XCTAssertEqual(try clocks.isEnabled(clock: 2).get(), true)
    XCTAssertEqual(try clocks.rate(clock: 2).get(), 1)
  }

  func testWhatDoesNotExistOrIsKeptFromThisSystemIsRefused() async throws {
    var configuration = board()
    configuration.clocks[2].denied = true
    let bench = try await Bench.started(configuration)
    let clocks = try bench.clocks
    // A resource that does not exist costs the platform nothing.
    let (_, cost) = try bench.commands {
      XCTAssertTrue(isInvalid(clocks.describe(clock: 3)))
      XCTAssertTrue(isInvalid(clocks.rate(clock: -1)))
      XCTAssertTrue(isInvalid(try bench.regulators.setEnabled(regulator: 2, true)))
      XCTAssertTrue(isInvalid(try bench.resets.pulse(reset: 2)))
      XCTAssertTrue(isInvalid(try bench.domains.setOn(domain: 1 << 40, true)))
    }
    XCTAssertEqual(cost, 0)
    XCTAssertTrue(isInvalid(clocks.describe(clock: 2)))
    XCTAssertTrue(isInvalid(clocks.setEnabled(clock: 2, true)))
    XCTAssertTrue(isInvalid(clocks.setRate(clock: 2, hertz: 32_768, rounding: .closest)))
    XCTAssertFalse(bench.model.clocks[2].enabled)
    // The others are not affected.
    XCTAssertEqual(try clocks.rate(clock: 0).get(), 1_843_200)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testRegulatorsAreDescribedEnabledAndSet() async throws {
    let bench = try await Bench.started()
    let regulators = try bench.regulators
    XCTAssertEqual(regulators.regulatorCount, 2)
    XCTAssertEqual(
      try regulators.describe(regulator: 0).get(),
      RegulatorDescription(
        name: "vdd-core", levels: .range(lowest: 600_000, highest: 1_200_000, step: 12_500)))
    XCTAssertEqual(
      try regulators.describe(regulator: 1).get(),
      RegulatorDescription(
        name: "panel-negative-bias-supply",
        levels: .discrete([-6_000_000, -5_400_000, -4_000_000])))

    XCTAssertEqual(try regulators.isEnabled(regulator: 0).get(), false)
    XCTAssertEqual(try regulators.voltage(regulator: 0).get(), 800_000)
    try regulators.setVoltage(regulator: 0, microvolts: 912_500).get()
    try regulators.setEnabled(regulator: 0, true).get()
    XCTAssertEqual(try regulators.isEnabled(regulator: 0).get(), true)
    XCTAssertEqual(try regulators.voltage(regulator: 0).get(), 912_500)

    // A negative supply.
    XCTAssertEqual(try regulators.voltage(regulator: 1).get(), -5_400_000)
    try regulators.setVoltage(regulator: 1, microvolts: -6_000_000).get()
    XCTAssertEqual(bench.model.regulators[1].microvolts, -6_000_000)

    // A level the supply does not have, and one no supply can be asked.
    XCTAssertTrue(isInvalid(regulators.setVoltage(regulator: 0, microvolts: 900_001)))
    let (_, cost) = bench.commands {
      XCTAssertTrue(isInvalid(regulators.setVoltage(regulator: 0, microvolts: 1 << 40)))
    }
    XCTAssertEqual(cost, 0)
    XCTAssertEqual(try regulators.voltage(regulator: 0).get(), 912_500)

    try regulators.setEnabled(regulator: 0, false).get()
    XCTAssertEqual(bench.model.regulators[0].history, ["912500 uV", "on", "off"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testResetsAreHeldLetGoAndPulsed() async throws {
    let bench = try await Bench.started()
    let resets = try bench.resets
    XCTAssertEqual(resets.resetCount, 2)
    XCTAssertEqual(
      try resets.describe(reset: 0).get(),
      ResetDescription(name: "usb-phy", latencyMicroseconds: 150))
    XCTAssertEqual(
      try resets.describe(reset: 1).get(),
      ResetDescription(name: "the-reset-of-the-ethernet-mac", latencyMicroseconds: nil))

    try resets.setAsserted(reset: 0, true).get()
    XCTAssertTrue(bench.model.resets[0].asserted)
    XCTAssertFalse(bench.model.resets[1].asserted)
    try resets.setAsserted(reset: 0, false).get()
    XCTAssertFalse(bench.model.resets[0].asserted)
    try resets.pulse(reset: 1).get()
    XCTAssertEqual(bench.model.resets[0].history, ["assert", "release"])
    XCTAssertEqual(bench.model.resets[1].history, ["pulse"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPowerDomainsAreReadAndTurnedOnAndOff() async throws {
    var configuration = board()
    configuration.domains.append(SimulatedSCMIPowerDomain(name: "retention", state: 0x0000_0005))
    configuration.domains.append(SimulatedSCMIPowerDomain(name: "deep", state: 0x4000_0009))
    var later = SimulatedSCMIPowerDomain(name: "later")
    later.synchronous = false
    later.asynchronous = true
    configuration.domains.append(later)
    let bench = try await Bench.started(configuration)
    let domains = try bench.domains
    XCTAssertEqual(domains.domainCount, 5)
    XCTAssertEqual(try domains.describe(domain: 0).get(), PowerDomainDescription(name: "gpu"))
    XCTAssertEqual(try domains.describe(domain: 1).get().name, "the-video-decoder-and-encoder")

    XCTAssertEqual(try domains.state(domain: 0).get(), .off)
    XCTAssertEqual(try domains.state(domain: 1).get(), .on)
    XCTAssertEqual(try domains.state(domain: 2).get(), .other(identifier: 5, retains: true))
    XCTAssertEqual(try domains.state(domain: 3).get(), .other(identifier: 9, retains: false))

    try domains.setOn(domain: 0, true).get()
    XCTAssertEqual(try domains.state(domain: 0).get(), .on)
    try domains.setOn(domain: 2, false).get()
    XCTAssertEqual(try domains.state(domain: 2).get(), .off)
    XCTAssertEqual(bench.model.domains[0].history, ["on"])

    // A domain the platform only changes after it answers cannot be
    // promised to be in the state when the call returns.
    XCTAssertTrue(isUnsupported(domains.setOn(domain: 4, true)))
    XCTAssertEqual(try domains.state(domain: 4).get(), .off)
    XCTAssertEqual(bench.model.findings, [])
  }

  /// A seeded run of everything, against what the test itself keeps.
  func testARandomRunLeavesThePlatformAsAsked() async throws {
    for seed in 1...6 as ClosedRange<UInt64> {
      var random = Lehmer(state: seed)
      var configuration = board()
      configuration.answerNanoseconds = seed % 2 == 0 ? 40_000 : 0
      configuration.hasInterrupt = seed % 3 == 0
      configuration.areaBytes = [64, 128, 256][Int(seed % 3)]
      let bench = try await Bench.started(configuration)
      var enabled = [false, false, false]
      var hertz: [UInt64] = [1_843_200, 148_500_000, 32_768]
      var asserted = [false, false]
      var on = [false, true]
      for _ in 0..<400 {
        switch Int.random(in: 0..<7, using: &random) {
        case 0:
          let clock = Int.random(in: 0..<3, using: &random)
          enabled[clock].toggle()
          try bench.clocks.setEnabled(clock: clock, enabled[clock]).get()
        case 1:
          let wanted = UInt64.random(in: 25_000_000...6_000_000_000, using: &random)
          hertz[1] = try bench.clocks.setRate(clock: 1, hertz: wanted, rounding: .closest).get()
          let distance = hertz[1] > wanted ? hertz[1] - wanted : wanted - hertz[1]
          XCTAssertLessThanOrEqual(distance, 62_500)
          XCTAssertEqual((hertz[1] - 25_000_000) % 125_000, 0)
        case 2:
          let clock = Int.random(in: 0..<3, using: &random)
          XCTAssertEqual(try bench.clocks.isEnabled(clock: clock).get(), enabled[clock])
          XCTAssertEqual(try bench.clocks.rate(clock: clock).get(), hertz[clock])
        case 3:
          let reset = Int.random(in: 0..<2, using: &random)
          asserted[reset].toggle()
          try bench.resets.setAsserted(reset: reset, asserted[reset]).get()
        case 4:
          let domain = Int.random(in: 0..<2, using: &random)
          on[domain].toggle()
          try bench.domains.setOn(domain: domain, on[domain]).get()
        case 5:
          let domain = Int.random(in: 0..<2, using: &random)
          XCTAssertEqual(try bench.domains.state(domain: domain).get(), on[domain] ? .on : .off)
        default:
          let step = Int64.random(in: 0...48, using: &random)
          try bench.regulators.setVoltage(regulator: 0, microvolts: 600_000 + step * 12_500).get()
          XCTAssertEqual(try bench.regulators.voltage(regulator: 0).get(), 600_000 + step * 12_500)
        }
      }
      XCTAssertEqual(bench.model.clocks.map(\.enabled), enabled)
      XCTAssertEqual(bench.model.clocks.map(\.hertz), hertz)
      XCTAssertEqual(bench.model.resets.map(\.asserted), asserted)
      XCTAssertEqual(bench.model.domains.map { $0.state == 0 }, on)
      XCTAssertEqual(bench.model.findings, [], "seed \(seed)")
      // An interrupt for an answer that was there before anybody waited
      // is the port loop's to complete.
      bench.driver.interruptDelivered()
      XCTAssertFalse(bench.model.interruptAsserted)
    }
  }

  // MARK: Performance domains

  func testPerformanceDomainsAreDescribedWithLevelsNamesAndScale() async throws {
    let bench = try await Bench.started()
    let performance = try bench.performance
    XCTAssertEqual(performance.domainCount, 2)
    XCTAssertEqual(performance.powerScale, .milliwatts)
    XCTAssertEqual(
      try performance.describe(domain: 0).get(),
      PerformanceDomainDescription(
        name: "cpu-cluster",
        levels: [
          PerformanceLevel(level: 100, powerCost: 10, transitionLatencyMicroseconds: 20),
          PerformanceLevel(level: 200, powerCost: 25, transitionLatencyMicroseconds: 30),
          PerformanceLevel(level: 400, powerCost: 60, transitionLatencyMicroseconds: 45),
        ], sustainedPerformanceLevel: 200, sustainedFrequencyKilohertz: 1_200_000))
    // A name longer than the attributes hold comes from the extended
    // command of version 3.
    XCTAssertEqual(
      try performance.describe(domain: 1).get().name, "the-graphics-processor-cluster")
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPerformanceLevelsArriveWholeHoweverLongTheAnswerIsCut() async throws {
    var configuration = board()
    configuration.entriesPerAnswer = 1
    var levels: [SimulatedSCMIPerformanceLevel] = []
    for index in 0..<40 {
      levels.append(
        SimulatedSCMIPerformanceLevel(
          level: UInt32(100 + index * 7), powerCost: UInt32(index),
          transitionLatencyMicroseconds: UInt32(10 + index)))
    }
    configuration.performanceDomains[0].levels = levels
    let bench = try await Bench.started(configuration)
    let described = try bench.performance.describe(domain: 0).get()
    XCTAssertEqual(described.levels.count, 40)
    XCTAssertEqual(described.levels.last?.level, 100 + 39 * 7)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAPerformanceLevelIsReadAndSet() async throws {
    let bench = try await Bench.started()
    let performance = try bench.performance
    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    try performance.setLevel(domain: 0, level: 400).get()
    XCTAssertEqual(try performance.level(domain: 0).get(), 400)
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 400)

    // A level the domain does not have is refused before the platform is
    // asked, and one the domain cannot be given is unsupported.
    let (_, cost) = try bench.commands {
      XCTAssertTrue(isInvalid(performance.setLevel(domain: 0, level: 300)))
    }
    XCTAssertEqual(cost, 0)
    XCTAssertEqual(try performance.level(domain: 0).get(), 400)
    var configuration = board()
    configuration.performanceDomains[0].canSetLevel = false
    let fixed = try await Bench.started(configuration)
    XCTAssertTrue(isUnsupported(try fixed.performance.setLevel(domain: 0, level: 200)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPerformanceLimitsAreReadAndSet() async throws {
    let bench = try await Bench.started()
    let performance = try bench.performance
    XCTAssertEqual(try performance.limits(domain: 0).get(), PerformanceLimits(lower: nil, upper: nil))
    try performance.setLimits(domain: 0, PerformanceLimits(lower: 100, upper: 200)).get()
    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: 100, upper: 200))
    XCTAssertEqual(bench.model.performanceDomains[0].lowerLimit, 100)
    XCTAssertEqual(bench.model.performanceDomains[0].upperLimit, 200)
    // Taking a side away writes that side's table boundary: wire zero is
    // the protocol's partial-update sentinel, not a clear request.
    try performance.setLimits(domain: 0, PerformanceLimits(lower: nil, upper: 200)).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 200, 100])
    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: nil, upper: 200))
    // A level the domain does not have is refused before the platform is
    // asked; a ceiling below the floor is the platform's refusal.
    let (_, cost) = try bench.commands {
      XCTAssertTrue(isInvalid(performance.setLimits(domain: 0, PerformanceLimits(lower: 300, upper: nil))))
    }
    XCTAssertEqual(cost, 0)
    XCTAssertTrue(
      isInvalid(performance.setLimits(domain: 0, PerformanceLimits(lower: 400, upper: 100))))
    XCTAssertEqual(bench.model.performanceDomains[0].upperLimit, 200)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testTheIndexedWireTranslatesPerformanceLevelsBothWays() async throws {
    var configuration = board()
    configuration.performanceVersion = 0x4_0000
    var domain = configuration.performanceDomains[0]
    domain.indexing = true
    // Positions need not resemble the levels they select.
    domain.levels[0].index = 7
    domain.levels[1].index = 3
    domain.levels[2].index = 9
    domain.levels[0].indicativeFrequencyKilohertz = 600_000
    domain.levels[1].indicativeFrequencyKilohertz = 1_200_000
    domain.levels[2].indicativeFrequencyKilohertz = 2_000_000
    configuration.performanceDomains[0] = domain
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    XCTAssertEqual(described.levels[1].indicativeFrequencyKilohertz, 1_200_000)

    XCTAssertEqual(try performance.level(domain: 0).get(), 100)
    try performance.setLevel(domain: 0, level: 400).get()
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 400)
    try performance.setLimits(domain: 0, PerformanceLimits(lower: 100, upper: 200)).get()
    XCTAssertEqual(bench.model.performanceDomains[0].lowerLimit, 100)
    XCTAssertEqual(bench.model.performanceDomains[0].upperLimit, 200)
    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: 100, upper: 200))
    try performance.setLimits(domain: 0, PerformanceLimits(lower: nil, upper: 200)).get()
    XCTAssertEqual(bench.model.performanceDomains[0].lowerLimit, 100)
    XCTAssertEqual(
      try performance.limits(domain: 0).get(), PerformanceLimits(lower: nil, upper: 200))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAPreVersion4PlatformHasNoIndexedWireOrFrequencies() async throws {
    var configuration = board()
    configuration.performanceDomains[0].indexing = true
    configuration.performanceDomains[0].levels[0].indicativeFrequencyKilohertz = 600_000
    let bench = try await Bench.started(configuration)
    let performance = try bench.performance
    let described = try performance.describe(domain: 0).get()
    XCTAssertNil(described.levels[0].indicativeFrequencyKilohertz)
    try performance.setLevel(domain: 0, level: 200).get()
    XCTAssertEqual(bench.model.performanceDomains[0].currentLevel, 200)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testThePerformancePowerScaleFollowsTheProtocolAttributes() async throws {
    var micro = board()
    micro.powerScaleMilliwatts = false
    micro.powerScaleMicrowatts = true
    let microBench = try await Bench.started(micro)
    XCTAssertEqual(try microBench.performance.powerScale, .microwatts)
    // The microwatt bit does not exist before version 3.
    var old = micro
    old.performanceVersion = 0x2_0000
    let oldBench = try await Bench.started(old)
    XCTAssertEqual(try oldBench.performance.powerScale, .unitless)
    var abstract = board()
    abstract.powerScaleMilliwatts = false
    let abstractBench = try await Bench.started(abstract)
    XCTAssertEqual(try abstractBench.performance.powerScale, .unitless)
  }

  func testConflictingDuplicatePerformanceLevelsAreHardwareEvidence() async throws {
    var configuration = board()
    configuration.performanceDomains[0].levels.append(
      SimulatedSCMIPerformanceLevel(level: 100, powerCost: 99, transitionLatencyMicroseconds: 20))
    let bench = try await Bench.started(configuration)
    XCTAssertTrue(isHardware(try bench.performance.describe(domain: 0)))
    // An exact copy of a level the list repeats is the benign firmware
    // quirk: the first table entry stands.
    var repeated = board()
    repeated.performanceDomains[0].levels.append(
      SimulatedSCMIPerformanceLevel(level: 100, powerCost: 10, transitionLatencyMicroseconds: 20))
    let repeatedBench = try await Bench.started(repeated)
    XCTAssertEqual(try repeatedBench.performance.describe(domain: 0).get().levels.count, 3)
  }

  func testWhatPerformanceDomainsDoNotHaveIsRefused() async throws {
    let bench = try await Bench.started()
    let performance = try bench.performance
    let (_, cost) = try bench.commands {
      XCTAssertTrue(isInvalid(performance.describe(domain: 2)))
      XCTAssertTrue(isInvalid(performance.level(domain: -1)))
      XCTAssertTrue(isInvalid(performance.setLevel(domain: 9, level: 100)))
    }
    XCTAssertEqual(cost, 0)
    var configuration = board()
    configuration.performanceDomains = []
    let without = try await Bench.started(configuration)
    XCTAssertNil(without.manager.registered[PerformanceFamily.familyName])
    XCTAssertEqual(bench.model.findings, [])
  }
}
