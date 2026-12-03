import Foundation
import HostedConformance

// `tarwin-hosted-conformance` — the hosted conformance execution driver.
//
//   tarwin-hosted-conformance --list
//   tarwin-hosted-conformance --output <new-dir> [--build <id>]
//     [--suite <name>] [--case <key>] [--timeout <seconds>] [--in-process]
//
// `--list` emits the machine-readable wiring: one row per case with its
// acceptance-catalog key, suite, title and virtual CPU count. A run executes
// the selected cases sequentially, each on its own freshly booted hosted
// machine inside a child process. The output directory, which must not
// already exist, is created before the first case; each case's capture lands
// as it completes and the index finishes the run. Isolation keeps a
// crashing or hanging case from taking the rest of the validation run with
// it; `--in-process` remains for a debugger that deliberately wants the
// direct in-process runner. `--timeout` is the per-case wall-clock bound in
// seconds, not a kernel measurement.
//
// Exit: 0 every executed case passed, 1 any case failed or is not verified,
// 2 invocation error. A green run is hosted development evidence only
// (TarwinHosted.md HS-017): it never satisfies the aarch64, x64 and rv64
// acceptance of Tarwin.md section 1.4.

struct InvocationError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private func value(of argument: String, in arguments: inout [String]) throws -> String {
  guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else {
    throw InvocationError("missing value for \(argument)")
  }
  let value = arguments[index + 1]
  arguments.removeSubrange(index...index + 1)
  return value
}

private func safeID(_ value: String) -> Bool {
  !value.isEmpty && value.utf8.count <= 128 && value != "." && value != ".."
    && value.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        || [45, 46, 95].contains($0)
    }
}

private func currentExecutableURL() throws -> URL {
  guard let invoked = CommandLine.arguments.first, !invoked.isEmpty else {
    throw InvocationError("the executable was invoked without a path")
  }
  let manager = FileManager.default
  if invoked.contains("/") {
    let url = URL(fileURLWithPath: invoked).standardizedFileURL
    guard manager.isExecutableFile(atPath: url.path) else {
      throw InvocationError("the running executable is not available for isolated cases")
    }
    return url
  }
  for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
    let path = String(directory) + "/" + invoked
    if manager.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
  }
  throw InvocationError("the running executable is not on PATH for isolated cases")
}

private func runChildReport(arguments: [String]) throws -> Bool {
  guard arguments.count == 3, arguments[0] == "--child-report" else { return false }
  let key = arguments[1]
  guard let kase = allHostedCases().first(where: { $0.key == key }) else {
    throw InvocationError("no case \(key)")
  }
  let result = HostedRunner().run(kase)
  do {
    try Data(renderHostedChildReport(result).utf8).write(
      to: URL(fileURLWithPath: arguments[2]), options: .atomic)
  } catch {
    throw InvocationError("the isolated case report could not be written")
  }
  return true
}

@main enum HostedConformanceMain {
  static func main() throws {
    var arguments = Array(CommandLine.arguments.dropFirst())
    if try runChildReport(arguments: arguments) { return }
    if arguments.contains("--list") {
      guard arguments == ["--list"] else {
        throw InvocationError("--list takes no other arguments")
      }
      for suite in hostedSuites() {
        for kase in suite.cases {
          print("case\t\(kase.key)\t\(suite.name)\tcpus-\(kase.cpuCount)\t\(kase.title)")
        }
      }
      return
    }

    let output = try value(of: "--output", in: &arguments)
    let build = try (arguments.contains("--build") ? value(of: "--build", in: &arguments) : "development")
    var timeoutSeconds = 120.0
    if arguments.contains("--timeout") {
      let raw = try value(of: "--timeout", in: &arguments)
      guard let parsed = Double(raw), parsed.isFinite, parsed >= 1, parsed <= 3_600 else {
        throw InvocationError("--timeout must be a finite number of seconds from 1 to 3600")
      }
      timeoutSeconds = parsed
    }
    let inProcess = arguments.contains("--in-process")
    if inProcess { arguments.removeAll { $0 == "--in-process" } }
    var suites: [String] = []
    var cases: [String] = []
    while arguments.contains("--suite") { suites.append(try value(of: "--suite", in: &arguments)) }
    while arguments.contains("--case") { cases.append(try value(of: "--case", in: &arguments)) }
    guard arguments.isEmpty else {
      throw InvocationError("unknown arguments: \(arguments.joined(separator: " "))")
    }
    guard safeID(build) else { throw InvocationError("unsafe build identifier") }

    let all = allHostedCases()
    var selected: [HostedCase] = []
    if suites.isEmpty && cases.isEmpty {
      selected = all
    } else {
      for suite in suites {
        let matches = all.filter { $0.suite == suite }
        guard !matches.isEmpty else { throw InvocationError("no cases in suite \(suite)") }
        selected.append(contentsOf: matches)
      }
      for key in cases {
        guard let match = all.first(where: { $0.key == key }) else {
          throw InvocationError("no case \(key)")
        }
        if !selected.contains(where: { $0.key == key }) { selected.append(match) }
      }
    }

    let identity = HostedEvidenceIdentity(
      collection: UUID().uuidString, arch: HostedEvidenceIdentity.hostArch, build: build)
    let runner = HostedRunner()
    let isolated: HostedIsolatedRunner?
    if inProcess {
      isolated = nil
    } else {
      isolated = HostedIsolatedRunner(
        executableURL: try currentExecutableURL(), timeoutSeconds: timeoutSeconds)
    }
    var evidence = try HostedEvidenceWriter(directory: output)
    var results: [HostedCaseResult] = []
    for kase in selected {
      let result = isolated?.run(kase) ?? runner.run(kase)
      results.append(result)
      try evidence.writeCapture(identity: identity, result: result)
      FileHandle.standardOutput.write(
        Data(
          "\(result.kase.key)\t\(result.outcome.status.rawValue)\t\(result.outcome.summary)\n"
            .utf8))
    }
    let index = try evidence.finish(identity: identity)
    FileHandle.standardOutput.write(Data("index\t\(index)\n".utf8))
    let failed = results.contains { $0.outcome.status != .pass }
    exit(failed ? 1 : 0)
  }
}
