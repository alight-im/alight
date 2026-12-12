import Foundation
import ProcessControl

#if canImport(Metal)
  import Metal
#endif

enum HostEntryStatus: String {
  case pass
  case fail
  case notVerified = "not-verified"
}

struct HostEntryResult {
  let entry: HostSuiteEntry
  let status: HostEntryStatus
  let exitCode: Int32?
  let durationMilliseconds: Int
  let logPath: String
  let reason: String
}

enum HostSuiteInvocation: Equatable {
  case list
  case run(root: String, output: String, entries: [HostSuiteEntry])
  case usage(String)
}

private let hostSuiteUsage =
  "usage: tarwin-host-suites --list | <tarwin-root> <new-output-directory> --all | <tarwin-root> <new-output-directory> [--suite <name>]... [--entry <id>]..."

func parseHostSuiteArguments(
  _ args: [String], registry: [HostSuiteEntry] = hostSuiteEntries
) -> HostSuiteInvocation {
  if args == ["--list"] { return .list }
  let duplicateIDs = hostSuiteDuplicateEntryIDs(registry)
  guard duplicateIDs.isEmpty else {
    return .usage("duplicate host-suite entries: \(duplicateIDs.joined(separator: ","))")
  }
  guard args.count >= 3 else { return .usage(hostSuiteUsage) }
  let root = args[0]
  let output = args[1]
  var selected: [HostSuiteEntry] = []
  var seen = Set<String>()
  var index = 2
  var all = false
  while index < args.count {
    let option = args[index]
    if option == "--all" {
      all = true
      index += 1
      continue
    }
    guard option == "--suite" || option == "--entry", index + 1 < args.count else {
      return .usage(hostSuiteUsage)
    }
    let value = args[index + 1]
    let additions: [HostSuiteEntry]
    if option == "--suite" {
      additions = hostSuiteEntries(suite: value, registry: registry)
    } else {
      additions = hostSuiteEntry(id: value, registry: registry).map { [$0] } ?? []
    }
    guard !additions.isEmpty else {
      return .usage("unknown \(option == "--suite" ? "suite" : "entry"): \(value)")
    }
    for entry in additions where seen.insert(entry.id).inserted { selected.append(entry) }
    index += 2
  }
  if all {
    for entry in registry where seen.insert(entry.id).inserted { selected.append(entry) }
  }
  guard !selected.isEmpty else { return .usage(hostSuiteUsage) }
  return .run(root: root, output: output, entries: selected)
}

func hostRequirementSatisfied(_ requirement: HostSuiteRequirement) -> Bool {
  switch requirement {
  case .apple:
    #if os(macOS)
      return true
    #else
      return false
    #endif
  case .metal:
    #if canImport(Metal)
      // Metal is a runtime device requirement, not merely a SDK requirement:
      // a host without a usable Metal device must report the entry as
      // unverified instead of failing or silently skipping its tests.
      return MTLCreateSystemDefaultDevice() != nil
    #else
      return false
    #endif
  case .qemu:
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    return ["qemu-system-aarch64", "qemu-system-x86_64", "qemu-system-riscv64"]
      .allSatisfy { executableInSearchPath($0, path: path) != nil }
  case .lldb:
    let environment = ProcessInfo.processInfo.environment
    let path = environment["PATH"] ?? ""
    if let override = environment["TARWIN_LLDB"], !override.isEmpty {
      if override.contains("/") {
        return FileManager.default.isExecutableFile(atPath: override)
      }
      return executableInSearchPath(override, path: path) != nil
    }
    return executableInSearchPath("lldb", path: path) != nil
  case .timeout:
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    return executableInSearchPath("timeout", path: path) != nil
  }
}

func executableInHostPath(_ name: String, path: String) -> String? {
  executableInSearchPath(name, path: path)
}

/// Exact-case existence for a registered path. A case-insensitive volume
/// answers `fileExists` for a path whose real casing differs, which hides
/// wiring that is broken on the case-sensitive systems the same suites run
/// on, so every component is compared against the parent directory's exact
/// listing rather than resolved by the filesystem.
func hostExactCaseFileExists(atPath path: String) -> Bool {
  let fileManager = FileManager.default
  guard fileManager.fileExists(atPath: path) else { return false }
  // Registry paths may name sibling packages through `..`. Exactness is a
  // property of the real components after lexical normalization, not
  // permission for a case variant to pass.
  let absolute = path.hasPrefix("/") ? path : fileManager.currentDirectoryPath + "/" + path
  var components: [String] = []
  for component in absolute.split(separator: "/") {
    if component == "." { continue }
    if component == ".." {
      if !components.isEmpty { components.removeLast() }
    } else {
      components.append(String(component))
    }
  }
  guard !components.isEmpty else { return true }
  var directory = "/"
  for component in components.dropLast() {
    guard let names = try? fileManager.contentsOfDirectory(atPath: directory),
      names.contains(component)
    else { return false }
    directory = directory == "/" ? "/\(component)" : "\(directory)/\(component)"
  }
  guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else { return false }
  return names.contains(components[components.count - 1])
}

/// The machine-wide compile queue. `TARWIN_SWIFTQ` names the command or an
/// executable path; without it the runner discovers `swiftq` on PATH. A host
/// without the queue has missing harness evidence, never permission to run a
/// compile outside the queue.
func hostSwiftQCommand(environment: [String: String]) -> String? {
  let path = environment["PATH"] ?? ""
  guard let configured = environment["TARWIN_SWIFTQ"], !configured.isEmpty else {
    return executableInSearchPath("swiftq", path: path)
  }
  if configured.contains("/") {
    return FileManager.default.isExecutableFile(atPath: configured) ? configured : nil
  }
  return executableInSearchPath(configured, path: path)
}

private func decimalPrefix(in characters: some Collection<Character>) -> Int? {
  var value = 0
  var digits = false
  for character in characters {
    guard let ascii = character.asciiValue, (48...57).contains(ascii) else { break }
    let multiplied = value.multipliedReportingOverflow(by: 10)
    guard !multiplied.overflow else { return nil }
    let added = multiplied.partialValue.addingReportingOverflow(Int(ascii - 48))
    guard !added.overflow else { return nil }
    value = added.partialValue
    digits = true
  }
  return digits ? value : nil
}

// Swift Testing ends with "Test run with N tests"; XCTest prints
// "Executed N tests" once per suite and once for the run aggregate, which is
// the last such line in the log. A target mixing both frameworks produces
// both formats, so the run count is the Swift Testing total plus the XCTest
// aggregate; either format alone must still produce a count.
func swiftTestRunCount(in output: String) -> Int? {
  var testingTotal = 0
  var seenTesting = false
  var xctestAggregate: Int?
  for line in output.components(separatedBy: .newlines) {
    // Require the framework's own line shape. An arbitrary test may print the
    // same words to stdout; that text must not manufacture a run count.
    // A run that passed with known issues is summarized under another mark.
    if line.hasPrefix("✔ Test run with ") || line.hasPrefix("━ Test run with ") {
      if let value = decimalPrefix(in: line.dropFirst("✔ Test run with ".count)) {
        seenTesting = true
        testingTotal += value
      }
      continue
    }
    // Per-suite counts print before the run aggregate, so the last indented
    // "Executed N tests" line in the log is the aggregate for the whole run.
    if line.hasPrefix("\t Executed ") {
      if let value = decimalPrefix(in: line.dropFirst("\t Executed ".count)) {
        xctestAggregate = value
      }
    }
  }
  switch (seenTesting, xctestAggregate) {
  case (true, .some(let aggregate)): return testingTotal + aggregate
  case (true, .none): return testingTotal
  case (false, .some(let aggregate)): return aggregate
  case (false, .none): return nil
  }
}

// A skipped test is not evidence. Swift Testing reports skips as
// "➜ Test … skipped"; XCTest reports "Test Case … skipped". Either means the
// host did not execute every assertion selected by the target filter.
func swiftTestHasSkippedTests(in output: String) -> Bool {
  for line in output.components(separatedBy: .newlines) {
    if line.hasPrefix("➜ Test "), line.contains(" skipped") { return true }
    if line.contains("Test Case"), line.contains(" skipped") { return true }
  }
  return false
}

/// Whether a run that exited zero recorded a known issue: an expectation the
/// test's author marked as an open finding. The run did not fail, and the
/// behaviour under test was not shown either.
func swiftTestHasKnownIssues(in output: String) -> Bool {
  for line in output.components(separatedBy: .newlines)
  where line.hasPrefix("━ Test ") && line.contains(" known issue") {
    return true
  }
  return false
}

private func hostSafeName(_ value: String) -> String {
  String(value.map { character in
    character.isLetter || character.isNumber || character == "." || character == "-" ? character : "-"
  })
}

private func hostSuiteExecutionKind(_ entry: HostSuiteEntry) -> String {
  switch entry.execution {
  case .swiftTest: return "swift-test"
  case .script: return "script"
  }
}

private func writeHostReport(_ results: [HostEntryResult], to url: URL) throws {
  var text = "entry\tsuite\texecution\tpackage\tfilter\tstatus\treason\texit\tduration-ms\tlog\trelated-cases\trequirements\n"
  for result in results {
    text += [
      result.entry.id,
      hostSuiteEntrySuites(result.entry).joined(separator: ","),
      hostSuiteExecutionKind(result.entry),
      result.entry.packagePath,
      result.entry.filter,
      result.status.rawValue,
      result.reason,
      result.exitCode.map(String.init) ?? "-",
      String(result.durationMilliseconds),
      result.logPath,
      result.entry.relatedCases.joined(separator: ","),
      result.entry.requirements.map(\.rawValue).joined(separator: ","),
    ].joined(separator: "\t") + "\n"
  }
  try text.write(to: url, atomically: true, encoding: .utf8)
}

func runSwiftTest(
  entry: HostSuiteEntry,
  package: String,
  output: URL,
  swiftq: String,
  swift: String,
  nice: String,
  environment: [String: String]
) -> HostEntryResult {
  let logURL = output.appendingPathComponent(hostSafeName(entry.id) + ".log")
  if !FileManager.default.createFile(atPath: logURL.path, contents: nil) {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: 0,
      logPath: logURL.path, reason: "cannot-create-log")
  }
  guard let log = try? FileHandle(forWritingTo: logURL) else {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: 0,
      logPath: logURL.path, reason: "cannot-open-log")
  }
  defer { try? log.close() }

  let configured = environment["TARWIN_HOST_SUITE_TIMEOUT_SECONDS"].flatMap(TimeInterval.init)
  let timeout = configured.flatMap { $0 > 0 ? $0 : nil } ?? 1800
  let run = runControlledProcess(
    executable: nice,
    arguments: [
      "-n", "10", swiftq, "run", swift, "test", "--package-path", package,
      "--filter", entry.filter, "-j", "2",
    ],
    environment: environment,
    nullInput: FileHandle.nullDevice,
    output: log,
    timeout: timeout)
  let duration = run.durationMilliseconds
  if case .spawnFailed = run.termination {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: duration,
      logPath: logURL.path, reason: "cannot-start-swift-test")
  }
  if case .waitFailed = run.termination {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: duration,
      logPath: logURL.path, reason: "cannot-monitor-swift-test")
  }

  let exitCode: Int32?
  let terminatedCleanly: Bool
  switch run.termination {
  case .exit(let code):
    exitCode = code
    terminatedCleanly = code == 0
  case .signaled:
    exitCode = nil
    terminatedCleanly = false
  case .spawnFailed, .waitFailed:
    exitCode = nil
    terminatedCleanly = false
  }
  let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
  let count = swiftTestRunCount(in: text)
  let skipped = swiftTestHasSkippedTests(in: text)
  let knownIssues = swiftTestHasKnownIssues(in: text)
  let status: HostEntryStatus
  if run.expired || !terminatedCleanly {
    status = .fail
  } else if skipped || knownIssues || count == nil || count == 0 {
    status = .notVerified
  } else {
    status = .pass
  }
  let reason: String
  if run.expired {
    reason = "timeout"
  } else if case .signaled(let signal) = run.termination {
    reason = "signal-" + String(signal)
  } else if case .exit(let code) = run.termination, code != 0 {
    reason = "swift-test-exit-" + String(code)
  } else if skipped {
    reason = "skipped-tests"
  } else if knownIssues {
    reason = "known-issues"
  } else if count == nil {
    reason = "missing-test-run-count"
  } else if count == 0 {
    reason = "zero-matched-tests"
  } else {
    reason = "passed"
  }
  return HostEntryResult(
    entry: entry, status: status, exitCode: exitCode,
    durationMilliseconds: duration, logPath: logURL.path, reason: reason)
}

/// The shell a checked-in diagnostic is written for, read from its first
/// line: `bash` when the script says so, the POSIX shell otherwise. Either is
/// found on `PATH`; the path a script's first line spells is never used.
func hostScriptShell(firstLine: String) -> String {
  guard firstLine.hasPrefix("#!") else { return "sh" }
  let words = firstLine.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" })
  let named = words.contains { word in
    word == "bash" || word.hasSuffix("/bash")
  }
  return named ? "bash" : "sh"
}

/// The environment a script states it cannot run without: every variable it
/// expands as `${NAME:?…}`, in order of first use. A host that has not set one
/// (a firmware directory, a second toolchain) cannot run the script, which is
/// missing harness evidence and not a failed kernel assertion.
///
/// `unconditionalOnly` keeps the expansions on lines that start in the first
/// column: those are reached on every run, so the runner can report them
/// without starting the script. One inside a branch or a function is needed
/// on some runs only and is found from the shell's own refusal afterwards
/// (`hostScriptRefusedForEnvironment`).
func hostScriptRequiredEnvironment(_ text: String, unconditionalOnly: Bool = false) -> [String] {
  var names: [String] = []
  for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
    if unconditionalOnly, let first = line.first, first == " " || first == "\t" { continue }
    var rest = line[...]
    while let open = rest.range(of: "${") {
      rest = rest[open.upperBound...]
      let name = rest.prefix { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
      let after = rest[name.endIndex...]
      guard let first = name.first, !first.isNumber, after.hasPrefix(":?") || after.hasPrefix("?")
      else { continue }
      if !names.contains(String(name)) { names.append(String(name)) }
    }
  }
  return names
}

/// The variable a failed script stopped for: one the script requires, the
/// host has not set and the shell named in its refusal (`…: NAME: message`).
func hostScriptRefusedForEnvironment(
  script text: String, output: String, environment: [String: String]
) -> String? {
  for name in hostScriptRequiredEnvironment(text) where (environment[name] ?? "").isEmpty {
    for line in output.split(separator: "\n") where line.contains(" " + name + ": ") || line.hasPrefix(name + ": ") {
      return name
    }
  }
  return nil
}

/// Whether a script refuses to run without a first argument (`${1:?…}`).
func hostScriptRequiresArgument(_ text: String) -> Bool {
  text.contains("${1:?") || text.contains("${1?")
}

/// Whether a script that exited zero said that positive execution evidence is
/// absent. The rv64 probes (decision AR-059) report an emulator without the
/// extension under test as `<probe>: NOT RUN` and exit zero; some x64 probes
/// instead run a bounded feature-detection path and explicitly decline
/// positive execution evidence when the processor model lacks the measured
/// extension. The label form is deliberately exact: probes with partial
/// optional-boundary coverage print positive evidence first and only then
/// name the unrun optional form later in the line, and that missing optional
/// equipment must not erase the positive evidence the probe produced.
func hostScriptReportedNoPositiveExecution(_ output: String) -> Bool {
  if output.contains("positive execution not claimed") { return true }
  for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
    let indented = line.drop(while: { $0 == " " || $0 == "\t" })
    guard let colon = indented.firstIndex(of: ":") else { continue }
    let label = indented[..<colon]
    guard !label.isEmpty, label.count <= 160 else { continue }
    let evidence = indented[colon...].dropFirst()
    guard evidence.hasPrefix(" NOT RUN") else { continue }
    let boundary = evidence.dropFirst(" NOT RUN".count).first
    if boundary == nil || boundary == "," || boundary == "(" || boundary == ")" || boundary == " " {
      return true
    }
  }
  return false
}

/// What a finished script is evidence of.
func hostScriptOutcome(
  expired: Bool, termination: ControlledTermination, output: String
) -> (status: HostEntryStatus, reason: String) {
  if expired { return (.fail, "timeout") }
  switch termination {
  case .spawnFailed: return (.notVerified, "cannot-start-script")
  case .waitFailed: return (.notVerified, "cannot-monitor-script")
  case .signaled(let signal): return (.fail, "signal-" + String(signal))
  case .exit(77):
    // The probes' convention for a host that cannot run them at all (no
    // hardware virtualization, a processor without the extension under
    // test). Nothing was observed, so nothing passed and nothing failed.
    return (.notVerified, "script-skipped")
  case .exit(2):
    // The diagnostic scripts reserve exit 2 for an unavailable tool,
    // emulator or invalid local invocation. That is missing harness
    // evidence, not a failed kernel assertion.
    return (.notVerified, "script-unavailable")
  case .exit(0):
    // A silent zero exit cannot be evidence that the emulator rows ran. The
    // scripts under test print one line for each completed diagnostic.
    if !output.contains(where: { !$0.isWhitespace }) { return (.notVerified, "empty-script-output") }
    // Nor can one whose output says that positive execution evidence is absent.
    if hostScriptReportedNoPositiveExecution(output) { return (.notVerified, "script-not-run") }
    return (.pass, "passed")
  case .exit(let code):
    return (.fail, "script-exit-" + String(code))
  }
}

func hostScriptShell(_ script: String) -> String {
  guard let handle = FileHandle(forReadingAtPath: script) else { return "sh" }
  defer { try? handle.close() }
  let head = (try? handle.read(upToCount: 256)) ?? Data()
  let line = String(decoding: head, as: UTF8.self).split(
    separator: "\n", maxSplits: 1, omittingEmptySubsequences: false
  ).first
  return hostScriptShell(firstLine: line.map(String.init) ?? "")
}


private func fileIsSymbolicLink(_ path: String) -> Bool {
  (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
}

private func validWorkEvidencePath(_ relative: String) -> Bool {
  let components = relative.split(separator: "/", omittingEmptySubsequences: false)
  return !components.isEmpty && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
}

// Copy the small machine-readable evidence a script declares out of its
// ephemeral build and boot work directory. Only regular files are evidence:
// copying a symlink or device node out of a guest or emulator workspace would
// export whatever host object it names rather than the script's report.
private func publishWorkEvidence(entry: HostSuiteEntry, work: URL, output: URL) -> Bool {
  guard !entry.workEvidenceFiles.isEmpty else { return true }
  let evidenceRoot = output.appendingPathComponent(hostSafeName(entry.id) + ".evidence")
  try? FileManager.default.removeItem(at: evidenceRoot)
  var complete = true
  for relative in entry.workEvidenceFiles {
    guard validWorkEvidencePath(relative) else {
      complete = false
      continue
    }
    var container = work
    var containerIsPlainDirectory = true
    for component in relative.split(separator: "/").dropLast() {
      container = container.appendingPathComponent(String(component))
      guard !fileIsSymbolicLink(container.path),
        let attributes = try? FileManager.default.attributesOfItem(atPath: container.path),
        attributes[.type] as? FileAttributeType == .typeDirectory
      else {
        containerIsPlainDirectory = false
        break
      }
    }
    let source = work.appendingPathComponent(relative)
    guard containerIsPlainDirectory, !fileIsSymbolicLink(source.path),
      let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
      attributes[.type] as? FileAttributeType == .typeRegular
    else {
      complete = false
      continue
    }
    let target = evidenceRoot.appendingPathComponent(relative)
    do {
      try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: source, to: target)
    } catch {
      complete = false
    }
  }
  return complete
}

func runScript(
  entry: HostSuiteEntry,
  script: String,
  output: URL,
  nice: String,
  environment: [String: String]
) -> HostEntryResult {
  let logURL = output.appendingPathComponent(hostSafeName(entry.id) + ".log")
  if !FileManager.default.createFile(atPath: logURL.path, contents: nil) {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: 0,
      logPath: logURL.path, reason: "cannot-create-log")
  }
  guard let log = try? FileHandle(forWritingTo: logURL) else {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: 0,
      logPath: logURL.path, reason: "cannot-open-log")
  }
  defer { try? log.close() }

  let configured = environment["TARWIN_HOST_SUITE_TIMEOUT_SECONDS"].flatMap(TimeInterval.init)
  let timeout = configured.flatMap { $0 > 0 ? $0 : nil } ?? 1800
  // The checked-in diagnostics are intentionally not executable files: they
  // are run through the host shell discovered by `nice`/PATH, never through a
  // fixed machine path. The process group still belongs to the controlled
  // child, so timeout cleanup reaches the shell, compiler and emulator tree.
  var arguments = ["-n", "10", hostScriptShell(script), script]
  var work: URL?
  if entry.takesWorkDirectory {
    let directory = output.appendingPathComponent(hostSafeName(entry.id) + ".work")
    try? FileManager.default.removeItem(at: directory)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      return HostEntryResult(
        entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: 0,
        logPath: logURL.path, reason: "cannot-create-work-directory")
    }
    arguments.append(directory.path)
    work = directory
  }
  defer { if let work { try? FileManager.default.removeItem(at: work) } }
  let run = runControlledProcess(
    executable: nice,
    arguments: arguments,
    environment: environment,
    nullInput: FileHandle.nullDevice,
    output: log,
    timeout: timeout)
  let duration = run.durationMilliseconds
  if case .spawnFailed = run.termination {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: duration,
      logPath: logURL.path, reason: "cannot-start-script")
  }
  if case .waitFailed = run.termination {
    return HostEntryResult(
      entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: duration,
      logPath: logURL.path, reason: "cannot-monitor-script")
  }

  var exitCode: Int32?
  if case .exit(let code) = run.termination { exitCode = code }
  let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
  var (status, reason) = hostScriptOutcome(
    expired: run.expired, termination: run.termination, output: text)
  if status == .fail, !run.expired, case .exit = run.termination,
    let source = try? String(contentsOfFile: script, encoding: .utf8),
    let name = hostScriptRefusedForEnvironment(script: source, output: text, environment: environment)
  {
    status = .notVerified
    reason = "missing-environment-" + name
  }
  if let work, !publishWorkEvidence(entry: entry, work: work, output: output), status == .pass {
    status = .notVerified
    reason = "missing-work-evidence"
  }
  return HostEntryResult(
    entry: entry, status: status, exitCode: exitCode,
    durationMilliseconds: duration, logPath: logURL.path, reason: reason)
}

func printHostSuiteList() {
  print("suite\tentry\texecution\tpackage\tfilter\trelated-cases\trequirements")
  for entry in hostSuiteEntries {
    print(
      [
        hostSuiteEntrySuites(entry).joined(separator: ","), entry.id, hostSuiteExecutionKind(entry),
        entry.packagePath,
        entry.filter,
        entry.relatedCases.joined(separator: ","),
        entry.requirements.map(\.rawValue).joined(separator: ","),
      ].joined(separator: "\t"))
  }
}

// Runs selected hosted suites sequentially. Hosted passes are development
// evidence only; they are never emitted as physical or QEMU acceptance rows.
public func runHostSuites(_ args: [String]) -> Int32 {
  switch parseHostSuiteArguments(args) {
  case .list:
    printHostSuiteList()
    return 0
  case .usage(let message):
    print(message)
    return 2
  case .run(let root, let output, let entries):
    let fileManager = FileManager.default
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue,
      !fileManager.fileExists(atPath: output)
    else {
      print("tarwin-host-suites needs an existing tarwin root and a new output directory")
      return 2
    }
    let outputURL = URL(fileURLWithPath: output)
    do {
      try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: false)
    } catch {
      print("cannot create output directory: \(error.localizedDescription)")
      return 2
    }

    let environment = ProcessInfo.processInfo.environment
    let path = environment["PATH"] ?? ""
    let swift = executableInHostPath("swift", path: path)
    let swiftq = hostSwiftQCommand(environment: environment)
    let nice = executableInHostPath("nice", path: path)
    var results: [HostEntryResult] = []
    for entry in entries {
      let result: HostEntryResult
      let missingRequirement = entry.requirements.contains { !hostRequirementSatisfied($0) }
      var unavailable: [String] = []
      if nice == nil { unavailable.append("missing-nice") }
      if missingRequirement { unavailable.append("missing-host-requirement") }
      var package = ""
      var script = ""
      switch entry.execution {
      case .swiftTest(let packagePath, _):
        package = URL(fileURLWithPath: root).appendingPathComponent(packagePath).path
        let manifest = URL(fileURLWithPath: package).appendingPathComponent("Package.swift").path
        if swift == nil { unavailable.append("missing-swift") }
        if swiftq == nil { unavailable.append("missing-swiftq") }
        if !hostExactCaseFileExists(atPath: manifest) { unavailable.append("missing-package") }
      case .script(let scriptPath):
        script = URL(fileURLWithPath: root).appendingPathComponent(scriptPath).path
        if !hostExactCaseFileExists(atPath: script) {
          unavailable.append("missing-script")
        } else if executableInHostPath(hostScriptShell(script), path: path) == nil {
          unavailable.append("missing-shell")
        } else if let text = try? String(contentsOfFile: script, encoding: .utf8) {
          for name in hostScriptRequiredEnvironment(text, unconditionalOnly: true)
          where (environment[name] ?? "").isEmpty {
            unavailable.append("missing-environment-" + name)
          }
        }
      }
      if !unavailable.isEmpty {
        result = HostEntryResult(
          entry: entry, status: .notVerified, exitCode: nil, durationMilliseconds: 0, logPath: "-",
          reason: unavailable.joined(separator: ","))
      } else {
        switch entry.execution {
        case .swiftTest:
          result = runSwiftTest(
            entry: entry, package: package, output: outputURL, swiftq: swiftq!, swift: swift!, nice: nice!,
            environment: environment)
        case .script:
          result = runScript(
            entry: entry, script: script, output: outputURL, nice: nice!, environment: environment)
        }
      }
      results.append(result)
      print("\(result.status.rawValue)\t\(hostSuiteEntrySuites(entry).joined(separator: ","))\t\(entry.id)\t\(result.reason)")
    }

    do {
      try writeHostReport(results, to: outputURL.appendingPathComponent("host-suites.tsv"))
    } catch {
      print("cannot write host suite report: \(error.localizedDescription)")
      return 2
    }
    if swift == nil { print("not-verified\tall\tswift discovery") }
    if swiftq == nil { print("not-verified\tall\tswiftq discovery") }
    if nice == nil { print("not-verified\tall\tnice discovery") }
    return results.allSatisfy { $0.status == .pass } ? 0 : 1
  }
}
