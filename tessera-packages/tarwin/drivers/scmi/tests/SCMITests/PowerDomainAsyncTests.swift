import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Asynchronous power-domain transitions: a domain the platform only
/// finishes after answering is turned through the agent-directed lane, the
/// state itself changes when the delayed response completes it, and the
/// synchronous form keeps its exact wire shape where it exists.
final class PowerDomainAsyncTests: XCTestCase {
  /// A board whose second domain is asynchronous-only and whose third is
  /// both, behind an event lane.
  private func asyncBoard(_ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in })
    -> SimulatedSCMIConfiguration
  {
    var configuration = board()
    var asynchronous = SimulatedSCMIPowerDomain(name: "always-late", state: 1 << 30)
    asynchronous.synchronous = false
    asynchronous.asynchronous = true
    var both = SimulatedSCMIPowerDomain(name: "either-way", state: 1 << 30)
    both.asynchronous = true
    configuration.domains.append(asynchronous)
    configuration.domains.append(both)
    configuration.hasEventChannel = true
    configure(&configuration)
    return configuration
  }

  private func started(_ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in })
    async throws -> Bench
  {
    let bench = Bench(asyncBoard(configure))
    try await bench.start().get()
    return bench
  }

  func testAsynchronousOnlyDomainTransitionsThroughTheEventLane() async throws {
    let bench = try await started()
    let domains = try bench.domains
    try domains.setOn(domain: 2, true).get()
    // The command was the power domain's state set, and the completion is
    // exactly one delayed response on the lane.
    let commands = bench.model.commands()
    guard let last = commands.last else { return XCTFail("no commands") }
    XCTAssertEqual(last.protocol, SCMIProtocolID.powerDomain)
    XCTAssertEqual(last.message, 0x4)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.eventInterrupts, 1)
    // The transition completed with the response: the domain is on, its
    // history records the completed transition, and a read agrees.
    XCTAssertEqual(bench.model.domains[2].history, ["on"])
    XCTAssertEqual(try domains.state(domain: 2).get(), .on)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousOffTransitionCompletesWithTheResponse() async throws {
    let bench = try await started()
    let domains = try bench.domains
    try domains.setOn(domain: 2, true).get()
    try domains.setOn(domain: 2, false).get()
    XCTAssertEqual(bench.model.domains[2].history, ["on", "off"])
    XCTAssertEqual(bench.model.domains[2].state, 1 << 30)
    XCTAssertEqual(try domains.state(domain: 2).get(), .off)
    XCTAssertEqual(bench.model.delayedResponses, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousOnlyDomainWithoutTheLaneIsUnsupported() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    let domains = try bench.domains
    // The description is legitimate discovery evidence and costs its one
    // command; the set is refused before any state-set command is sent.
    _ = try domains.describe(domain: 2).get()
    let before = bench.model.commandCount
    XCTAssertTrue(isUnsupported(domains.setOn(domain: 2, true)))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.domains[2].history, [])
    XCTAssertEqual(try domains.state(domain: 2).get(), .off)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testDomainWithBothFormsKeepsTheSynchronousWire() async throws {
    let bench = try await started()
    let domains = try bench.domains
    try domains.setOn(domain: 3, true).get()
    // A domain the platform changes before it answers is never put on the
    // event lane: no delayed response exists and the state was already
    // the answer's evidence.
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.eventInterrupts, 0)
    XCTAssertEqual(bench.model.domains[3].history, ["on"])
    XCTAssertEqual(try domains.state(domain: 3).get(), .on)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testFailedDelayedResponseIsTheCommandsErrorAndNoTransition() async throws {
    let bench = try await started()
    bench.model.inject(.delayedStatus(-3))
    let domains = try bench.domains
    XCTAssertTrue(isInvalid(domains.setOn(domain: 2, true)))
    XCTAssertEqual(bench.model.domains[2].history, [])
    XCTAssertEqual(try domains.state(domain: 2).get(), .off)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testLateDelayedResponseIsTheCommandsTimeout() async throws {
    let bench = try await started()
    bench.model.inject(.delayedLate(nanoseconds: 2_000_000_000))
    let domains = try bench.domains
    XCTAssertTrue(isError(domains.setOn(domain: 2, true), .deviceNotResponding))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAnotherTokensDelayedResponseIsMalformedEvidence() async throws {
    let bench = try await started()
    bench.model.inject(.delayedOtherToken)
    let domains = try bench.domains
    XCTAssertTrue(isHardware(domains.setOn(domain: 2, true)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testDomainThatNeverChangesIsUnsupportedBeforeThePlatformIsAsked() async throws {
    let bench = try await started {
      $0.domains[2].asynchronous = false
    }
    let domains = try bench.domains
    _ = try domains.describe(domain: 2).get()
    let before = bench.model.commandCount
    XCTAssertTrue(isUnsupported(domains.setOn(domain: 2, true)))
    XCTAssertEqual(bench.model.commandCount, before)
    XCTAssertEqual(bench.model.findings, [])
  }
}
