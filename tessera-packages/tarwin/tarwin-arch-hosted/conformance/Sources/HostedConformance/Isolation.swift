import Foundation

#if os(macOS)
  import Darwin
#elseif os(Linux)
  import Glibc
#endif

// Isolated case execution. The ordinary runner is deliberately in-process:
// nothing between the case and the machine may weaken the kernel behavior
// being measured. The command-line driver executes each case in a child copy
// of itself, though, because validation must survive the failure it is there
// to find: a kernel panic path that crashes or wedges a case must produce a
// failed capture and the remaining cases must still run. This file is the
// child-report wire and the process boundary. The report is TSV with
// base64 payloads, never JSON, travels on a dedicated file rather than the
// child's diagnostic output streams, and is internal to two copies of the
// same executable.

private struct HostedIsolationError: Error {}

private func encodeChildField(_ value: String) -> String {
  Data(value.utf8).base64EncodedString()
}

private func decodeChildField(_ value: String) -> String? {
  guard let data = Data(base64Encoded: value) else { return nil }
  return String(data: data, encoding: .utf8)
}

/// Renders one executed case for the parent process. The shape is strict so
/// truncation or a partial crash report can never be mistaken for a case
/// outcome.
public func renderHostedChildReport(_ result: HostedCaseResult) -> String {
  var text = "hosted-conformance-child\tv1\n"
  text += "key\t\(result.kase.key)\n"
  text += "status\t\(result.outcome.status.rawValue)\n"
  text += "duration\t\(result.durationMicroseconds)\n"
  text += "summary\t\(encodeChildField(result.outcome.summary))\n"
  for row in result.outcome.rows {
    text += "row\t\(encodeChildField(row))\n"
  }
  text += "end\thosted-conformance-child\n"
  return text
}

/// Parses a child report. Anything malformed is nil rather than a guessed
/// case outcome: the parent reports the transport failure as not-verified
/// instead of inventing kernel evidence.
public func parseHostedChildReport(_ text: String, kase: HostedCase) -> HostedCaseResult? {
  var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  if lines.last == "" { lines.removeLast() }
  guard lines.count >= 6,
    lines[0] == "hosted-conformance-child\tv1",
    lines[1] == "key\t\(kase.key)",
    lines.last == "end\thosted-conformance-child"
  else { return nil }

  let statusFields = lines[2].split(separator: "\t", omittingEmptySubsequences: false)
  guard statusFields.count == 2, statusFields[0] == "status",
    let status = HostedCaseStatus(rawValue: String(statusFields[1]))
  else { return nil }
  let durationFields = lines[3].split(separator: "\t", omittingEmptySubsequences: false)
  guard durationFields.count == 2, durationFields[0] == "duration",
    let duration = UInt64(durationFields[1])
  else { return nil }
  let summaryFields = lines[4].split(separator: "\t", omittingEmptySubsequences: false)
  guard summaryFields.count == 2, summaryFields[0] == "summary",
    let summary = decodeChildField(String(summaryFields[1]))
  else { return nil }

  var rows: [String] = []
  for line in lines[5..<(lines.count - 1)] {
    let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard fields.count == 2, fields[0] == "row",
      let row = decodeChildField(String(fields[1]))
    else { return nil }
    rows.append(row)
  }
  return HostedCaseResult(
    kase: kase,
    outcome: HostedCaseOutcome(status: status, summary: summary, rows: rows),
    durationMicroseconds: duration)
}

/// Runs one case in another copy of this executable. A pass, fail or
/// not-verified reported by the child is returned unchanged. A timeout or
/// abnormal child termination is a case failure — the behavior under test
/// did not complete — while a spawn or malformed-transport failure is
/// not-verified because nothing reliable was observed.
public struct HostedIsolatedRunner: Sendable {
  public let executableURL: URL
  public let timeoutSeconds: TimeInterval

  public init(executableURL: URL, timeoutSeconds: TimeInterval) {
    self.executableURL = executableURL
    self.timeoutSeconds = timeoutSeconds
  }

  private func harnessResult(
    _ kase: HostedCase, status: HostedCaseStatus, summary: String, row: String,
    microseconds: UInt64
  ) -> HostedCaseResult {
    HostedCaseResult(
      kase: kase,
      outcome: HostedCaseOutcome(status: status, summary: summary, rows: [row]),
      durationMicroseconds: microseconds)
  }

  public func run(_ kase: HostedCase) -> HostedCaseResult {
    let started = Date()
    func elapsedMicroseconds() -> UInt64 {
      UInt64(max(0, Date().timeIntervalSince(started)) * 1_000_000)
    }

    let manager = FileManager.default
    let captureDirectory = NSTemporaryDirectory()
      + "/tarwin-hosted-conformance-\(UUID().uuidString)"
    let outputURL = URL(fileURLWithPath: captureDirectory + "/stdout")
    let errorURL = URL(fileURLWithPath: captureDirectory + "/stderr")
    let reportURL = URL(fileURLWithPath: captureDirectory + "/report")
    let outputHandle: FileHandle
    let errorHandle: FileHandle
    do {
      try manager.createDirectory(atPath: captureDirectory, withIntermediateDirectories: false)
      guard manager.createFile(atPath: outputURL.path, contents: nil),
        manager.createFile(atPath: errorURL.path, contents: nil)
      else { throw HostedIsolationError() }
      outputHandle = try FileHandle(forWritingTo: outputURL)
      errorHandle = try FileHandle(forWritingTo: errorURL)
    } catch {
      try? manager.removeItem(atPath: captureDirectory)
      return harnessResult(
        kase, status: .notVerified,
        summary: "the isolated case capture could not be prepared",
        row: "hosted-isolation\tcapture-preparation-failed",
        microseconds: elapsedMicroseconds())
    }
    defer {
      try? outputHandle.close()
      try? errorHandle.close()
      try? manager.removeItem(atPath: captureDirectory)
    }

    let process = Process()
    process.executableURL = executableURL
    process.arguments = ["--child-report", kase.key, reportURL.path]
    process.standardOutput = outputHandle
    process.standardError = errorHandle

    // The exit observer is armed before launch, so a child that finishes
    // immediately cannot race installation of its own completion notice.
    let completed = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in completed.signal() }

    do {
      try process.run()
    } catch {
      return harnessResult(
        kase, status: .notVerified,
        summary: "the isolated case process could not be started",
        row: "hosted-isolation\tlaunch-failed",
        microseconds: elapsedMicroseconds())
    }

    let boundedTimeout = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 0.001), 3_600) : 3_600
    let milliseconds = max(1, Int(boundedTimeout * 1_000))
    let wait = completed.wait(timeout: .now() + .milliseconds(milliseconds))
    var timedOut = false
    if wait == .timedOut {
      timedOut = true
      process.terminate()
      if completed.wait(timeout: .now() + .seconds(2)) == .timedOut, process.isRunning {
        #if os(macOS) || os(Linux)
          kill(process.processIdentifier, SIGKILL)
          _ = completed.wait(timeout: .now() + .seconds(2))
        #endif
      }
    }

    if timedOut {
      return harnessResult(
        kase, status: .fail,
        summary: "the isolated case did not finish inside its execution bound",
        row: "hosted-isolation\ttimeout\tcompleted-failed",
        microseconds: elapsedMicroseconds())
    }
    guard !process.isRunning else {
      return harnessResult(
        kase, status: .notVerified,
        summary: "the isolated case process could not be reaped",
        row: "hosted-isolation\tunreaped-child",
        microseconds: elapsedMicroseconds())
    }

    // Diagnostics on stdout and stderr are deliberately not the report
    // transport. Kernel or harness output there can never truncate or inject
    // a machine-readable outcome.
    let outputText = (try? Data(contentsOf: reportURL)).flatMap {
      String(data: $0, encoding: .utf8)
    } ?? ""
    guard process.terminationStatus == 0 else {
      return harnessResult(
        kase, status: .fail,
        summary: "the isolated case terminated before reporting an outcome",
        row: "hosted-isolation\tchild-terminated-before-report\tcompleted-failed",
        microseconds: elapsedMicroseconds())
    }
    guard let result = parseHostedChildReport(outputText, kase: kase) else {
      return harnessResult(
        kase, status: .notVerified,
        summary: "the isolated case report was malformed",
        row: "hosted-isolation\tmalformed-report",
        microseconds: elapsedMicroseconds())
    }
    return result
  }
}
