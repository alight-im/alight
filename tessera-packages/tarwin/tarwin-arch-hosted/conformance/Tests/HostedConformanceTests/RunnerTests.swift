import HostedConformance
import TarwinArchHostedMachine
import XCTest

// Harness behavior: the runner boots one machine per case, executes the
// registry deterministically, and the evidence envelope is written in its
// strict shape. What these tests never assert is outcome wording — a case's
// evidence is the kernel's behavior, and pinning it here would restate
// constants rather than test behavior.
final class RunnerTests: XCTestCase {
  func testEveryNonPowerCaseBootsItsOwnMachineAndRuns() {
    // power.10000-cycles is the acceptance-length hardware interaction and
    // belongs to an explicit conformance run, not to every edit-time harness
    // execution; the shorter power cases still execute in SuiteExecutionTests.
    let cases = allHostedCases().filter { $0.suite != HostedSuiteName.power }
    let runner = HostedRunner()
    let results = runner.runAll(cases)
    XCTAssertEqual(results.count, cases.count)
    for result in results {
      // Whatever the kernel did, the case executed: a machine was booted,
      // the body ran and reported one of the three outcomes with a summary.
      XCTAssertFalse(result.outcome.summary.isEmpty, "\(result.kase.key) reported nothing")
      XCTAssertFalse(result.outcome.rows.isEmpty, "\(result.kase.key) gathered no evidence rows")
    }
  }

  func testAMachineRefusalIsNotVerifiedNeverAPass() {
    let kase = HostedCase(key: "test.geometry", suite: "test", title: "t", cpuCount: 0) { _ in
      .passed("unreachable")
    }
    let result = HostedRunner().run(kase)
    XCTAssertEqual(result.outcome.status, .notVerified)
  }

  func testEvidenceEnvelopeShapeAndPerKeyCaptures() throws {
    let runner = HostedRunner()
    let kase = HostedCase(key: "test.evidence", suite: "test", title: "t") { _ in
      .passed("fine", rows: ["probe-row\t1\tcompleted-passed"])
    }
    let result = runner.run(kase)
    let identity = HostedEvidenceIdentity(
      collection: "C6B5A0E1-1E6B-4C5D-9E2F-1A2B3C4D5E6F", arch: "x64", build: "test")
    let directory = NSTemporaryDirectory() + "/hosted-conformance-test-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let index = try writeEvidence(results: [result], identity: identity, directory: directory)
    let indexText = try String(contentsOfFile: index, encoding: .utf8)
    XCTAssertTrue(indexText.hasPrefix("tarwin-hosted-conformance\tv1\t26.11.1\n"))
    XCTAssertTrue(indexText.contains("collection\t\(identity.collection)\n"))
    XCTAssertTrue(indexText.contains("case\ttest.evidence\ttest\tpass\t"))
    XCTAssertTrue(indexText.hasSuffix("end\ttarwin-hosted-conformance\n"))

    let capture = try String(
      contentsOfFile: directory + "/test.evidence.log", encoding: .utf8)
    XCTAssertTrue(capture.hasPrefix("tarwin-hosted-case\tv1\t26.11.1\n"))
    XCTAssertTrue(capture.contains("key\ttest.evidence\n"))
    XCTAssertTrue(capture.contains("probe-row\t1\tcompleted-passed\n"))
    XCTAssertTrue(capture.contains("end\ttarwin-hosted-case\n"))

    // A second write into the same directory is refused: no run mixing.
    XCTAssertThrowsError(
      try writeEvidence(results: [result], identity: identity, directory: directory))
  }

  func testIncrementalEvidenceWriterPublishesCapturesBeforeTheIndex() throws {
    let kase = HostedCase(key: "test.incremental", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let result = HostedCaseResult(kase: kase, outcome: .passed("fine"), durationMicroseconds: 1)
    let identity = HostedEvidenceIdentity(collection: UUID().uuidString, arch: "x64", build: "test")
    let directory = NSTemporaryDirectory() + "/hosted-conformance-test-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    var writer = try HostedEvidenceWriter(directory: directory)
    let capture = try writer.writeCapture(identity: identity, result: result)
    XCTAssertTrue(FileManager.default.fileExists(atPath: capture))
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory + "/hosted-conformance.tsv"))
    let index = try writer.finish(identity: identity)
    XCTAssertTrue(FileManager.default.fileExists(atPath: index))
  }

  func testEvidenceWriterRefusesAKeyThatEscapesItsDirectory() throws {
    let kase = HostedCase(key: "../escape", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let result = HostedCaseResult(kase: kase, outcome: .passed("fine"), durationMicroseconds: 1)
    let identity = HostedEvidenceIdentity(collection: UUID().uuidString, arch: "x64", build: "test")
    let directory = NSTemporaryDirectory() + "/hosted-conformance-test-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    var writer = try HostedEvidenceWriter(directory: directory)
    XCTAssertThrowsError(try writer.writeCapture(identity: identity, result: result))
  }

  func testEvidenceWriterRefusesASuiteThatInjectsARow() throws {
    let kase = HostedCase(key: "test.suite-injection", suite: "test\ninjected", title: "t") { _ in
      .passed("unreachable")
    }
    let result = HostedCaseResult(kase: kase, outcome: .passed("fine"), durationMicroseconds: 1)
    let identity = HostedEvidenceIdentity(collection: UUID().uuidString, arch: "x64", build: "test")
    let directory = NSTemporaryDirectory() + "/hosted-conformance-test-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    var writer = try HostedEvidenceWriter(directory: directory)
    XCTAssertThrowsError(try writer.writeCapture(identity: identity, result: result))
  }

  func testEvidenceWriterRefusesADuplicateCaptureKey() throws {
    let kase = HostedCase(key: "test.duplicate", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let result = HostedCaseResult(kase: kase, outcome: .passed("fine"), durationMicroseconds: 1)
    let identity = HostedEvidenceIdentity(collection: UUID().uuidString, arch: "x64", build: "test")
    let directory = NSTemporaryDirectory() + "/hosted-conformance-test-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    var writer = try HostedEvidenceWriter(directory: directory)
    try writer.writeCapture(identity: identity, result: result)
    XCTAssertThrowsError(try writer.writeCapture(identity: identity, result: result))
    let caseCollidingKase = HostedCase(key: "TEST.DUPLICATE", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let caseCollidingResult = HostedCaseResult(
      kase: caseCollidingKase, outcome: .passed("fine"), durationMicroseconds: 1)
    XCTAssertThrowsError(try writer.writeCapture(identity: identity, result: caseCollidingResult))
  }

  func testRegistryKeysAreUniqueAndCarryAcceptanceNames() {
    var seen: Set<String> = []
    for kase in allHostedCases() {
      XCTAssertTrue(seen.insert(kase.key).inserted, "duplicate key \(kase.key)")
      XCTAssertTrue(kase.key.contains("."), "\(kase.key) is not an acceptance-catalog key")
      XCTAssertGreaterThanOrEqual(kase.cpuCount, 1)
      XCTAssertGreaterThanOrEqual(kase.lineCount, 0)
      XCTAssertGreaterThanOrEqual(kase.messageVectorCount, 0)
    }
  }

  func testChildReportRoundTripPreservesTheExactOutcome() {
    let kase = HostedCase(key: "test.child", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let rows = ["row\twith\ttabs", "row with spaces and symbols !?=+"]
    let result = HostedCaseResult(
      kase: kase,
      outcome: .passed("summary with\nnewline", rows: rows),
      durationMicroseconds: 987)
    guard let parsed = parseHostedChildReport(renderHostedChildReport(result), kase: kase) else {
      XCTFail("the child report did not parse")
      return
    }
    XCTAssertEqual(parsed.outcome.status, .pass)
    XCTAssertEqual(parsed.outcome.summary, "summary with\nnewline")
    XCTAssertEqual(parsed.outcome.rows, rows)
    XCTAssertEqual(parsed.durationMicroseconds, 987)
  }

  func testMalformedChildReportIsRefused() {
    let kase = HostedCase(key: "test.child", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let result = HostedCaseResult(kase: kase, outcome: .passed("fine"), durationMicroseconds: 1)
    XCTAssertNil(
      parseHostedChildReport(
        renderHostedChildReport(result).replacingOccurrences(
          of: "end\thosted-conformance-child\n", with: ""),
        kase: kase))
  }
}
