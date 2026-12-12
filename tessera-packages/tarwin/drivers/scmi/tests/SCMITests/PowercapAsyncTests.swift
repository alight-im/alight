import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Asynchronous powercap changes: a domain advertising the form uses the
/// agent-directed lane, the cap changes only when the delayed response
/// completes it, and the synchronous command remains the exact fallback
/// where that completion cannot exist.
final class PowercapAsyncTests: XCTestCase {
  /// A board with one asynchronous powercap domain behind the event lane.
  private func asyncBoard(
    version: UInt32 = 0x2_0000,
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    var domain = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    domain.asynchronousCapSet = true
    configuration.powercapVersion = version
    configuration.powercapDomains = [domain]
    configuration.hasEventChannel = true
    configure(&configuration)
    return configuration
  }

  private func started(
    version: UInt32 = 0x2_0000,
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    let bench = Bench(asyncBoard(version: version, configure))
    try await bench.start().get()
    return bench
  }

  private func powercapSurface(_ bench: Bench) throws -> SCMIPowercaps {
    try XCTUnwrap(bench.driver.powercaps)
  }

  func testVersionTwoCapChangeUsesTheExactAsynchronousWire() async throws {
    let bench = try await started()
    let powercaps = try powercapSurface(bench)
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()

    XCTAssertEqual(bench.model.commandParameters().last, [0, 2, 1_000_000])
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.eventInterrupts, 1)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000"])
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 1_000_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testVersionThreeConcurrentLimitChangeUsesTheExactAsynchronousWire() async throws {
    let bench = try await started(version: 0x3_0000) { configuration in
      var long = SimulatedSCMIPowercapLimit(name: "CPL0-long", cap: 2_000_000, cai: 100_000)
      long.minimumCai = 50_000
      long.maximumCai = 500_000
      var short = SimulatedSCMIPowercapLimit(name: "CPL1-short", cap: 700_000, cai: 5_000)
      short.minimumPowerCap = 200_000
      short.maximumPowerCap = 1_000_000
      short.minimumCai = 1_000
      short.maximumCai = 10_000
      configuration.powercapDomains[0].limits = [long, short]
    }
    let powercaps = try powercapSurface(bench)
    try powercaps.setCap(domain: 0, limit: 1, cap: 400_000).get()

    XCTAssertEqual(bench.model.commandParameters().last, [0, 1, 2, 400_000])
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cpl1 cap 400000"])
    XCTAssertEqual(try powercaps.cap(domain: 0, limit: 1).get(), 400_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousCapFallsBackToSynchronousWithoutTheEventLane() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    let powercaps = try powercapSurface(bench)
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()

    XCTAssertEqual(bench.model.commandParameters().last, [0, 0, 1_000_000])
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.eventInterrupts, 0)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testVersionThreeCapFallsBackToTheExactSynchronousWireWithoutTheLane() async throws {
    let bench = try await started(version: 0x3_0000) { $0.hasEventChannel = false }
    let powercaps = try powercapSurface(bench)
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()

    XCTAssertEqual(bench.model.commandParameters().last, [0, 0, 0, 1_000_000])
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousCapFallsBackWhenTheEventAreaCannotCarryCompletion() async throws {
    let bench = try await started { $0.eventAreaBytes = 36 }
    let powercaps = try powercapSurface(bench)
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()

    XCTAssertEqual(bench.model.commandParameters().last, [0, 0, 1_000_000])
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testFailedDelayedResponseIsTheCommandsErrorAndNoCapChange() async throws {
    let bench = try await started()
    bench.model.inject(.delayedStatus(-3))
    let powercaps = try powercapSurface(bench)
    XCTAssertTrue(isInvalid(powercaps.setCap(domain: 0, cap: 1_000_000)))
    XCTAssertEqual(bench.model.powercapDomains[0].history, [])
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testMalformedDelayedResponsesAreEvidenceAndDoNotJamTheEventLane() async throws {
    let bench = try await started()
    let powercaps = try powercapSurface(bench)

    bench.model.inject(.delayedOtherToken)
    XCTAssertTrue(isHardware(powercaps.setCap(domain: 0, cap: 1_000_000)))
    bench.model.inject(.delayedShort)
    XCTAssertTrue(isHardware(powercaps.setCap(domain: 0, cap: 1_000_000)))
    bench.model.inject(.delayedLength(20))
    XCTAssertTrue(isHardware(powercaps.setCap(domain: 0, cap: 1_000_000)))

    try powercaps.setCap(domain: 0, cap: 1_000_000).get()
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 1_000_000)
    XCTAssertEqual(bench.model.delayedResponses, 4)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testLateDelayedResponseIsTheCommandsTimeoutAndNoCapChangeYet() async throws {
    let bench = try await started()
    bench.model.inject(.delayedLate(nanoseconds: 2_000_000_000))
    let powercaps = try powercapSurface(bench)
    XCTAssertTrue(isError(powercaps.setCap(domain: 0, cap: 1_000_000), .deviceNotResponding))
    XCTAssertEqual(bench.model.powercapDomains[0].history, [])
    XCTAssertEqual(bench.model.powercapDomains[0].cap, 2_000_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testIgnoredDelayedResponseCompletesSilentlyAfterTheOperation() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    func store(_ offset: UInt64, _ value: UInt32) throws {
      try bench.model.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered).get()
    }
    // CAP_SET with both flags set: asynchronous, with the delayed response
    // explicitly ignored. No agent-directed lane exists at all.
    let header = UInt32(0x5) | UInt32(SCMIProtocolID.powercap) << 10 | 1 << 18
    try store(0x14, 16)
    try store(0x18, header)
    try store(0x1c, 0)
    try store(0x20, 3)
    try store(0x24, 1_000_000)
    try store(0x04, 0)
    try bench.model.ring().get()

    XCTAssertEqual(bench.model.powercapDomains[0].cap, 2_000_000)
    bench.model.advance(nanoseconds: 9_999)
    XCTAssertEqual(bench.model.powercapDomains[0].cap, 2_000_000)
    bench.model.advance(nanoseconds: 1)
    XCTAssertEqual(bench.model.powercapDomains[0].cap, 1_000_000)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000"])
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.eventInterrupts, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSensorNotificationArrivingDuringCapWaitIsQueuedBeforeAnswer() async throws {
    let bench = try await started { configuration in
      var sensor = SimulatedSCMISensor(
        identifier: 7, name: "package", type: .watts, scale: -6, values: [2_537])
      sensor.tripPointCount = 2
      configuration.sensors = [sensor]
    }
    let sensors = try bench.sensors
    try sensors.setTripPointNotifications(sensor: 0, enabled: true).get()
    bench.model.emitSensorTripPoint(identifier: 7, point: 1, positive: true, agent: 9)

    let powercaps = try powercapSurface(bench)
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()
    XCTAssertEqual(
      try sensors.takeEvents().get(),
      PlatformSensorEventDrain(
        events: [.tripPoint(sensor: 0, agent: 9, point: 1, crossing: .positive)], dropped: 0))
    XCTAssertEqual(bench.model.sensorNotifications, 1)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap 1000000"])
    XCTAssertEqual(bench.model.findings, [])
  }
}
