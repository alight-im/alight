import Foundation
import XCTest

@testable import HostedConformance

// The isolated validation boundary, exercised with a small executable double:
// its stdout and stderr are diagnostic noise, while the strict outcome report
// is carried by the dedicated report file the parent passes to the child.
final class IsolationTests: XCTestCase {
  private func makeExecutableDouble(contents: String) throws -> URL {
    let directory = NSTemporaryDirectory()
      + "/hosted-isolation-test-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    let url = URL(fileURLWithPath: directory + "/child")
    try contents.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
  }

  private func removeParent(of url: URL) {
    try? FileManager.default.removeItem(atPath: url.deletingLastPathComponent().path)
  }

  func testDiagnosticOutputDoesNotContaminateTheReportTransport() throws {
    let child = try makeExecutableDouble(contents: """
      #!/bin/sh
      printf 'diagnostic noise on stdout\\n'
      printf 'diagnostic noise on stderr\\n' >&2
      {
        printf '%s\\t%s\\n' 'hosted-conformance-child' 'v1'
        printf '%s\\t%s\\n' 'key' 'test.isolated'
        printf '%s\\t%s\\n' 'status' 'pass'
        printf '%s\\t%s\\n' 'duration' '12'
        printf '%s\\t%s\\n' 'summary' 'Zm9v'
        printf '%s\\t%s\\n' 'end' 'hosted-conformance-child'
      } > "$3"
      exit 0
      """)
    defer { removeParent(of: child) }
    let kase = HostedCase(key: "test.isolated", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let result = HostedIsolatedRunner(executableURL: child, timeoutSeconds: 5).run(kase)
    XCTAssertEqual(result.outcome.status, .pass)
    XCTAssertEqual(result.outcome.summary, "foo")
    XCTAssertEqual(result.durationMicroseconds, 12)
  }

  func testAHangingChildIsBoundedAndScoredAsFailure() throws {
    let child = try makeExecutableDouble(contents: """
      #!/bin/sh
      printf 'the child began but never reported\\n'
      exec sleep 10
      """)
    defer { removeParent(of: child) }
    let kase = HostedCase(key: "test.hanging", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let started = Date()
    let result = HostedIsolatedRunner(executableURL: child, timeoutSeconds: 0.05).run(kase)
    XCTAssertEqual(result.outcome.status, .fail)
    XCTAssertEqual(result.outcome.rows, ["hosted-isolation\ttimeout\tcompleted-failed"])
    XCTAssertLessThan(Date().timeIntervalSince(started), 5)
  }

  func testAChildThatExitsWithoutAReportIsNotVerifiedTransportFailure() throws {
    let child = try makeExecutableDouble(contents: """
      #!/bin/sh
      printf 'diagnostics are not a report\\n'
      exit 0
      """)
    defer { removeParent(of: child) }
    let kase = HostedCase(key: "test.missing-report", suite: "test", title: "t") { _ in
      .passed("unreachable")
    }
    let result = HostedIsolatedRunner(executableURL: child, timeoutSeconds: 5).run(kase)
    XCTAssertEqual(result.outcome.status, .notVerified)
    XCTAssertEqual(result.outcome.rows, ["hosted-isolation\tmalformed-report"])
  }
}
