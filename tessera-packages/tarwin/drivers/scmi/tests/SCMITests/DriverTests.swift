import PlatformServices
import SCMI
import SCMISimulation
import TarwinDeviceKit
import XCTest

/// The driver as DeviceKit runs it, and the channel when the platform
/// misbehaves.
final class DriverTests: XCTestCase {
  func testStartRegistersAFamilyForEachProtocolThePlatformHas() async throws {
    let bench = try await Bench.started()
    XCTAssertEqual(
      Set(bench.manager.registered.keys),
      ["Clock", "Regulator", "Reset", "PowerDomain", "PinControl", "Performance"])
    XCTAssertEqual(bench.manager.properties["scmi.vendor"], .string("Tessera"))
    XCTAssertEqual(
      bench.manager.properties["scmi.protocols"],
      .array([.u64(0x11), .u64(0x13), .u64(0x14), .u64(0x16), .u64(0x17), .u64(0x19)]))
    XCTAssertEqual(bench.manager.properties["performance-domain.count"], .u64(2))
    XCTAssertEqual(bench.manager.properties["clock.count"], .u64(3))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("Tessera/Model"))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testBothBindingsAreMatchedAndOtherNodesDeclined() async {
    for compatible in ["arm,scmi", "arm,scmi-smc"] {
      let bench = Bench(properties: [
        "dt.compatible": .array([.string("vendor,thing"), .string(compatible)])
      ])
      let accepted = await bench.driver.probe(node: bench.manager.info)
      XCTAssertEqual(accepted, .accept(0))
    }
    let other = Bench(properties: ["dt.compatible": .string("arm,pl061")])
    guard case .decline = await other.driver.probe(node: other.manager.info) else {
      return XCTFail("a node that is not SCMI was accepted")
    }
    let started = await other.start()
    XCTAssertTrue(isUnsupported(started))
    XCTAssertEqual(other.model.commandCount, 0)
  }

  func testOnlyTheProtocolsThereBecomeFamilies() async throws {
    var configuration = board()
    configuration.regulators = []
    configuration.domains = []
    // One the driver does not know, one listed twice, and one answer
    // listing few at a time.
    configuration.otherProtocols = [0x12, 0x80, 0x12]
    configuration.protocolsPerAnswer = 1
    configuration.subVendor = nil
    configuration.implementationVersion = nil
    let bench = try await Bench.started(configuration)
    XCTAssertEqual(
      Set(bench.manager.registered.keys), ["Clock", "Reset", "PinControl", "Performance"])
    XCTAssertEqual(try bench.clocks.rate(clock: 0).get(), 1_843_200)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAProtocolThatIsListedAndNotThereIsLeftOut() async throws {
    var configuration = board()
    configuration.brokenProtocols = [SCMIProtocolID.voltage]
    let bench = try await Bench.started(configuration)
    XCTAssertEqual(
      Set(bench.manager.registered.keys),
      ["Clock", "Reset", "PowerDomain", "PinControl", "Performance"])
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("unusable"))
    try bench.resets.pulse(reset: 0).get()
  }

  func testAProtocolWithANewerMajorVersionIsLeftOut() async throws {
    var configuration = board()
    configuration.clockVersion = 0x4_0000
    configuration.pinControlVersion = 0x2_0000
    configuration.performanceVersion = 0x5_0000
    let bench = try await Bench.started(configuration)

    XCTAssertEqual(Set(bench.manager.registered.keys), ["Regulator", "Reset", "PowerDomain"])
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("unusable"))
    XCTAssertEqual(
      bench.model.commands().filter { $0.protocol == SCMIProtocolID.clock }.map { $0.message },
      [0x0, 0x10])
    XCTAssertEqual(
      bench.model.commands().filter { $0.protocol == SCMIProtocolID.pinControl }.map { $0.message },
      [0x0, 0x10])
    XCTAssertEqual(
      bench.model.commands().filter { $0.protocol == SCMIProtocolID.performance }.map { $0.message },
      [0x0, 0x10])
    try bench.regulators.setEnabled(regulator: 0, true).get()
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAProtocolWithANewerMajorVersionCanBeNegotiatedDown() async throws {
    var configuration = board()
    configuration.clockVersion = 0x4_0000
    configuration.negotiableVersions[SCMIProtocolID.clock] = [0x3_0000]
    configuration.clocks[0].possibleParents = [1]
    configuration.clocks[0].parent = 1
    configuration.clocks[0].dutyCyclePercent = 50
    let bench = try await Bench.started(configuration)

    XCTAssertEqual(
      bench.model.commands().filter { $0.protocol == SCMIProtocolID.clock }.map { $0.message },
      [0x0, 0x10, 0x1])
    var negotiated: UInt32 = 0
    bench.model.change { negotiated = $0.clockVersion }
    XCTAssertEqual(negotiated, 0x3_0000)
    XCTAssertEqual(try bench.clocks.parent(clock: 0).get(), 1)
    XCTAssertEqual(try bench.clocks.dutyCycle(clock: 0).get(), 50)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testANewerBaseProtocolCanBeNegotiatedDown() async throws {
    var configuration = board()
    configuration.baseVersion = 0x3_0000
    configuration.negotiableVersions[SCMIProtocolID.base] = [0x2_0000]
    let bench = try await Bench.started(configuration)

    XCTAssertEqual(
      Array(
        bench.model.commands().filter { $0.protocol == SCMIProtocolID.base }.map { $0.message }
          .prefix(3)),
      [0x0, 0x10, 0x1])
    var negotiated: UInt32 = 0
    bench.model.change { negotiated = $0.baseVersion }
    XCTAssertEqual(negotiated, 0x2_0000)
    XCTAssertEqual(try bench.clocks.rate(clock: 0).get(), 1_843_200)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAPlatformTheDriverCannotTalkToIsNotStarted() async {
    var newer = board()
    newer.baseVersion = 0x9_0000
    let unknown = await Bench(newer).start()
    XCTAssertTrue(isUnsupported(unknown))

    var small = board()
    small.areaBytes = 32
    let cramped = await Bench(small).start()
    XCTAssertTrue(isInvalid(cramped))

    let noSlot = Bench()
    noSlot.manager.hasSlot = false
    let slotless = await noSlot.start()
    XCTAssertTrue(isInvalid(slotless))

    let noDoorbell = Bench()
    noDoorbell.environment.missingDoorbell = true
    let silent = await noDoorbell.start()
    XCTAssertTrue(isInvalid(silent))
    XCTAssertEqual(noDoorbell.model.commandCount, 0)

    let gone = Bench()
    gone.model.remove()
    let removed = await gone.start()
    XCTAssertTrue(isError(removed, .deviceRemoved))

    let dead = Bench()
    dead.model.inject(.silent)
    let unanswered = await dead.start()
    XCTAssertTrue(isError(unanswered, .deviceNotResponding))
  }

  func testARefusedRegistrationFailsTheStartAndEndsWhatWasRegistered() async throws {
    let bench = Bench()
    bench.manager.refusedFamily = "Reset"
    let started = await bench.start()
    XCTAssertTrue(isInvalid(started))
    // What was registered before the refusal no longer reaches the platform.
    let (_, cost) = try bench.commands {
      XCTAssertTrue(isError(try bench.clocks.rate(clock: 0), .deviceRemoved))
    }
    XCTAssertEqual(cost, 0)
    XCTAssertEqual(bench.driver.diagnostics(topic: "state"), "")
  }

  func testSuspendedTheFamiliesRefuseAndResumedTheyWork() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    try clocks.setEnabled(clock: 0, true).get()
    let wrong = await bench.driver.suspend(target: .on)
    XCTAssertTrue(isInvalid(wrong))
    try await bench.driver.suspend(target: .off).get()
    let (_, cost) = bench.commands {
      XCTAssertTrue(isInvalid(clocks.setEnabled(clock: 0, false)))
      XCTAssertTrue(isInvalid(clocks.rate(clock: 0)))
    }
    XCTAssertEqual(cost, 0)
    try await bench.driver.resume().get()
    // The platform kept what it was asked.
    XCTAssertEqual(try clocks.isEnabled(clock: 0).get(), true)
    let again = await bench.driver.resume()
    XCTAssertTrue(isInvalid(again))
  }

  func testStoppedOrLeavingTheFamiliesAreGone() async throws {
    let leaving = try await Bench.started()
    try await leaving.driver.prepareForRemoval().get()
    XCTAssertTrue(isError(try leaving.resets.pulse(reset: 0), .deviceRemoved))
    try await leaving.driver.stop(reason: .removed).get()

    let stopped = try await Bench.started()
    try await stopped.driver.stop(reason: .unbind).get()
    let (_, cost) = try stopped.commands {
      XCTAssertTrue(isError(try stopped.domains.setOn(domain: 0, true), .deviceRemoved))
      XCTAssertTrue(isError(try stopped.clocks.describe(clock: 0), .deviceRemoved))
    }
    XCTAssertEqual(cost, 0)
    try await stopped.driver.stop(reason: .unbind).get()
    let late = await stopped.driver.suspend(target: .off)
    XCTAssertTrue(isInvalid(late))
  }

  func testAPlatformThatGoesAwayStaysGone() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    bench.model.remove()
    XCTAssertTrue(isError(clocks.rate(clock: 0), .deviceRemoved))
    let before = bench.model.accesses
    XCTAssertTrue(isError(clocks.rate(clock: 0), .deviceRemoved))
    XCTAssertTrue(isError(try bench.resets.pulse(reset: 0), .deviceRemoved))
    XCTAssertEqual(bench.model.accesses, before)
    try await bench.driver.stop(reason: .removed).get()
  }

  // MARK: The channel

  func testABusyPlatformIsAskedAgainAndThenGivenUpOn() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    bench.model.inject(.busy(1))
    let (rate, cost) = try bench.commands { try clocks.rate(clock: 0).get() }
    XCTAssertEqual(rate, 1_843_200)
    XCTAssertEqual(cost, 2)

    // One that stays busy is not asked for ever, and nothing was done.
    bench.model.inject(.busy(1000))
    let (result, tries) = bench.commands { clocks.setEnabled(clock: 0, true) }
    XCTAssertTrue(isHardware(result))
    XCTAssertLessThan(tries, 100)
    XCTAssertFalse(bench.model.clocks[0].enabled)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAPlatformThatNeverAnswersTimesOutAndItsAreaIsLeftAlone() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    bench.model.inject(.silent)
    let start = bench.model.nanoseconds
    XCTAssertTrue(isError(clocks.setEnabled(clock: 0, true), .deviceNotResponding))
    XCTAssertGreaterThan(bench.model.nanoseconds, start)
    // The platform still holds the area: nothing is written over the
    // command it has.
    XCTAssertTrue(isError(clocks.rate(clock: 0), .deviceNotResponding))
    XCTAssertTrue(isError(try bench.resets.pulse(reset: 0), .deviceNotResponding))
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertEqual(bench.model.resets[0].pulses, 0)
  }

  func testAnAnswerThatComesTooLateIsNotTakenForTheNextCommands() async throws {
    var configuration = board()
    configuration.hasInterrupt = true
    configuration.answerNanoseconds = 20_000
    let bench = try await Bench.started(configuration)
    bench.environment.responseMicroseconds = nil
    let clocks = try bench.clocks
    // Enable state control first discovers the clock's immutable
    // restrictions; the transport fault below is for the state command
    // itself, not that discovery.
    _ = try clocks.describe(clock: 0).get()
    bench.model.inject(.late(nanoseconds: 3_000_000_000))
    XCTAssertTrue(isError(clocks.setEnabled(clock: 0, true), .deviceNotResponding))
    // The platform finishes on its own time, and raises its interrupt for
    // a command nobody waits for any more.
    bench.model.advance(nanoseconds: 3_000_000_000)
    XCTAssertTrue(bench.model.clocks[0].enabled)
    XCTAssertTrue(bench.model.interruptAsserted)
    bench.driver.interruptDelivered()
    XCTAssertFalse(bench.model.interruptAsserted)
    // The next command gets its own answer.
    XCTAssertEqual(try clocks.rate(clock: 1).get(), 148_500_000)
    XCTAssertEqual(try clocks.isEnabled(clock: 0).get(), true)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertEqual(bench.environment.line.completions, bench.model.interrupts)
  }

  func testALateAnswersInterruptLeftPendingDoesNotEndTheNextWait() async throws {
    var configuration = board()
    configuration.hasInterrupt = true
    configuration.answerNanoseconds = 20_000
    let bench = try await Bench.started(configuration)
    bench.model.inject(.late(nanoseconds: 3_000_000_000))
    XCTAssertTrue(isError(try bench.clocks.rate(clock: 0), .deviceNotResponding))
    bench.model.advance(nanoseconds: 3_000_000_000)
    // The port loop has not run: the delivery is still there.
    XCTAssertEqual(try bench.clocks.rate(clock: 1).get(), 148_500_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAnswersThatAreNotAnswersAreErrorsAndTheChannelGoesOn() async throws {
    let bench = try await Bench.started()
    let clocks = try bench.clocks
    for fault in [
      SimulatedSCMIFault.otherHeader, .channelError, .length(0), .length(4), .length(10),
      .length(4096), .length(0xffff_fffc), .status(-9), .status(-10), .status(77),
    ] {
      bench.model.inject(fault)
      XCTAssertTrue(isHardware(clocks.rate(clock: 0)), "\(fault)")
      XCTAssertEqual(try clocks.rate(clock: 0).get(), 1_843_200, "\(fault)")
    }
    // An answer shorter than the command's answer is.
    bench.model.inject(.length(12))
    XCTAssertTrue(isHardware(clocks.rate(clock: 0)))
    // What the platform says of a command is what the caller hears.
    bench.model.inject(.status(-1))
    XCTAssertTrue(isUnsupported(clocks.setEnabled(clock: 0, true)))
    bench.model.inject(.status(-3))
    XCTAssertTrue(isInvalid(clocks.setEnabled(clock: 0, true)))
    bench.model.inject(.status(-5))
    XCTAssertTrue(isInvalid(clocks.setEnabled(clock: 0, true)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAListThatNeverEndsIsAnError() async throws {
    var configuration = board()
    configuration.entriesPerAnswer = 1
    let bench = try await Bench.started(configuration)
    bench.model.inject(.endlessList)
    let (result, cost) = try bench.commands { try bench.clocks.describe(clock: 0) }
    XCTAssertTrue(isHardware(result))
    XCTAssertLessThan(cost, 10)
    // Nothing of the failed description was kept.
    XCTAssertEqual(
      try bench.clocks.describe(clock: 0).get().rates,
      .discrete([1_843_200, 3_686_400, 7_372_800]))
  }

  func testWithAnInterruptCommandsWaitOnItAndEachDeliveryIsCompleted() async throws {
    var configuration = board()
    configuration.hasInterrupt = true
    configuration.answerNanoseconds = 300_000
    let bench = try await Bench.started(configuration)
    XCTAssertEqual(bench.environment.line.bound?.port, 70)
    XCTAssertEqual(bench.environment.line.bound?.key, 71)
    try bench.clocks.setEnabled(clock: 0, true).get()
    XCTAssertEqual(bench.model.interrupts, bench.model.commandCount)
    XCTAssertEqual(bench.environment.deliveries, bench.model.commandCount)
    XCTAssertEqual(bench.environment.line.completions, bench.model.commandCount)
    XCTAssertFalse(bench.model.interruptAsserted)
  }

  func testWithoutAnInterruptTheAreaIsPolledAndNoneIsAskedFor() async throws {
    var configuration = board()
    configuration.hasInterrupt = true
    configuration.answerNanoseconds = 300_000
    let bench = Bench(configuration)
    bench.environment.hasInterrupt = false
    try await bench.start().get()
    try bench.clocks.setEnabled(clock: 0, true).get()
    XCTAssertTrue(bench.model.clocks[0].enabled)
    XCTAssertEqual(bench.model.interrupts, 0)
    XCTAssertGreaterThan(bench.environment.pauses, 0)
  }

  func testFirmwaresTimeToAnswerIsTheTimeThePlatformIsGiven() async throws {
    var configuration = board()
    configuration.answerNanoseconds = 400_000_000
    let slow = Bench(configuration)
    slow.environment.responseMicroseconds = 1000
    let impatient = await slow.start()
    XCTAssertTrue(isError(impatient, .deviceNotResponding))

    let patient = Bench(configuration)
    patient.environment.responseMicroseconds = 1_000_000
    try await patient.start().get()
    XCTAssertEqual(try patient.clocks.rate(clock: 0).get(), 1_843_200)
  }
}
