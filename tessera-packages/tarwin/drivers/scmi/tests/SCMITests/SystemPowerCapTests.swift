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

  func testLateOnlyPlatformRefusesSynchronousTransition() async throws {
    var configuration = powerBoard()
    configuration.synchronousSystemPower = false
    let bench = try await Bench.started(configuration)
    let systemPower = try XCTUnwrap(bench.driver.systemPower)
    XCTAssertTrue(isUnsupported(systemPower.setState(.shutdown)))
    XCTAssertEqual(bench.model.systemPowerHistory, [])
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
    XCTAssertTrue(description.canSetPai)
    XCTAssertEqual(description.minimumPowerCap, 100_000)
    XCTAssertEqual(description.maximumPowerCap, 5_000_000)
    XCTAssertEqual(description.powerCapStep, 10_000)
    XCTAssertEqual(description.minimumPaiMicroseconds, 1_000)
    XCTAssertEqual(description.maximumPaiMicroseconds, 1_000_000)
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

  func testCapAndPaiRoundTrips() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 2_000_000)
    try powercaps.setCap(domain: 0, cap: 1_000_000).get()
    XCTAssertEqual(try powercaps.cap(domain: 0).get(), 1_000_000)
    XCTAssertEqual(try powercaps.pai(domain: 0).get(), 100_000)
    try powercaps.setPai(domain: 0, microseconds: 250_000).get()
    XCTAssertEqual(try powercaps.pai(domain: 0).get(), 250_000)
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
    XCTAssertTrue(isInvalid(powercaps.setPai(domain: 0, microseconds: 2_000_000)))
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
    configuration.powercapDomains[0].canSetPai = false
    configuration.powercapDomains[0].canMeasure = false
    let bench = try await Bench.started(configuration)
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    // The attributes command is the one discovery command; nothing may
    // follow it for a refused operation.
    XCTAssertTrue(isUnsupported(powercaps.setCap(domain: 0, cap: 1_000_000)))
    XCTAssertTrue(isUnsupported(powercaps.setPai(domain: 0, microseconds: 100_000)))
    XCTAssertTrue(isUnsupported(powercaps.measurements(domain: 0)))
    XCTAssertEqual(bench.model.powercapDomains[0].history, [])
  }

  func testMeasurements() async throws {
    let bench = try await Bench.started(powerBoard())
    let powercaps = try XCTUnwrap(bench.driver.powercaps)
    let measurements = try powercaps.measurements(domain: 0).get()
    XCTAssertEqual(measurements.power, 900_000)
    XCTAssertEqual(measurements.paiMicroseconds, 100_000)
  }

  func testInvertedBoundsAreMalformedEvidence() async throws {
    var configuration = powerBoard()
    configuration.powercapDomains[0].minimumPowerCap = 6_000_000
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
      if cap >= description.minimumPowerCap, cap <= description.maximumPowerCap {
        try result.get()
        XCTAssertEqual(try powercaps.cap(domain: domain).get(), cap)
      } else {
        XCTAssertTrue(isInvalid(result))
      }
    }
  }
}
