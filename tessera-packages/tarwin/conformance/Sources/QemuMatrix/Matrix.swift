import Foundation
import ProcessControl

struct MatrixCase: Equatable {
  let arch, key, profile: String
  let fault: String?

  init(arch: String, key: String, profile: String, fault: String? = nil) {
    self.arch = arch
    self.key = key
    self.profile = profile
    self.fault = fault
  }
}

// These are emulator-development rows, not §34 acceptance keys. A row passes
// only after the corresponding freestanding diagnostic process exits cleanly;
// the runner never converts a host unit test or a missing emulator into one.
func matrixCases() -> [MatrixCase] {
  var rows: [MatrixCase] = []
  for arch in ["aarch64", "x64", "rv64"] {
    rows.append(MatrixCase(arch: arch, key: "development.hv.stage-two", profile: "probe"))
    rows.append(MatrixCase(arch: arch, key: "development.memory.allocator", profile: "kernel"))
    rows.append(MatrixCase(arch: arch, key: "development.sched.boot-cpu", profile: "kernel"))
    rows.append(MatrixCase(arch: arch, key: "development.platform.console", profile: "kernel"))
    rows.append(MatrixCase(arch: arch, key: "development.hv.interrupt-timer", profile: "irq"))
    rows.append(
      MatrixCase(
        arch: arch, key: "development.storage.trfs-intact-page", profile: "storage", fault: "none"))
    rows.append(
      MatrixCase(
        arch: arch, key: "development.storage.trfs-payload-fault-rejection", profile: "storage",
        fault: "payload"))
  }
  return rows
}

func qemuExecutable(_ arch: String) -> String? {
  switch arch {
  case "aarch64": "qemu-system-aarch64"
  case "x64": "qemu-system-x86_64"
  case "rv64": "qemu-system-riscv64"
  default: nil
  }
}

func scriptISA(_ arch: String) -> String? {
  switch arch {
  case "aarch64": "arm"
  case "x64": "x64"
  case "rv64": "rv64"
  default: nil
  }
}

func executableInPath(_ name: String, path: String) -> String? {
  executableInSearchPath(name, path: path)
}

/// The machine-wide compile queue. `TARWIN_SWIFTQ` names the command or an
/// executable path; without it the matrix discovers `swiftq` on PATH. The
/// stage-two harness compiles its freestanding Swift probes inside the same
/// owner script that boots them, so the whole harness invocation is submitted
/// as one queued job rather than letting its compiler runs bypass the queue.
func matrixSwiftQCommand(environment: [String: String]) -> String? {
  let path = environment["PATH"] ?? ""
  guard let configured = environment["TARWIN_SWIFTQ"], !configured.isEmpty else {
    return executableInPath("swiftq", path: path)
  }
  if configured.contains("/") {
    return FileManager.default.isExecutableFile(atPath: configured) ? configured : nil
  }
  return executableInPath(configured, path: path)
}

func matrixHarnessArguments(swiftq: String, shell: String, script: String, isa: String, profile: String) -> [String] {
  ["-n", "10", swiftq, "run", shell, script, isa, profile]
}

func validToolchain(_ directory: String) -> Bool {
  ["swift", "swiftc", "clang", "ld.lld", "llvm-objcopy"].allSatisfy { name in
    FileManager.default.isExecutableFile(
      atPath: URL(fileURLWithPath: directory).appendingPathComponent(name).path)
  }
}

func findToolchain(_ environment: [String: String]) -> String? {
  // An explicit toolchain is authoritative. Falling back to PATH after the
  // operator named an incomplete one would measure a different compiler than
  // the requested run and make the matrix report false evidence.
  if let configured = environment["SWIFT_TOOLCHAIN"] {
    return validToolchain(configured) ? configured : nil
  }
  guard let path = environment["PATH"] else { return nil }
  for directory in path.split(separator: ":", omittingEmptySubsequences: true) {
    let dir = String(directory)
    if validToolchain(dir) { return dir }
  }
  return nil
}

struct ProfileNeed: Hashable {
  let arch, profile: String
  let fault: String?
}

enum MatrixStatus: String, Equatable {
  case pass
  case fail
  case notVerified = "not-verified"
}

struct ProfileOutcome {
  let status: MatrixStatus
  let capture: String
  let log: String
}

// The harness scripts reserve exit 2 for an unavailable or unimplemented
// diagnostic and the fixed matrix invocation is valid, so that status is
// missing evidence rather than a regression. Any other nonzero execution,
// signal or timeout is a failed diagnostic. A zero exit without its UART
// capture is incomplete harness evidence, never a pass.
func matrixProfileStatus(
  expired: Bool, termination: ControlledTermination, captureExists: Bool
) -> MatrixStatus {
  if expired { return .fail }
  switch termination {
  case .exit(0): return captureExists ? .pass : .notVerified
  case .exit(2): return .notVerified
  case .spawnFailed, .waitFailed: return .notVerified
  case .exit, .signaled: return .fail
  }
}

func matrixExitStatus(_ statuses: [MatrixStatus]) -> Int32 {
  if statuses.contains(.fail) { return 1 }
  return !statuses.isEmpty && statuses.allSatisfy { $0 == .pass } ? 0 : 2
}

private func runProfile(
  tarwinRoot: String, output: String, arch: String, profile: String, fault: String?, toolchain: String,
  nice: String, shell: String, swiftq: String, environment: [String: String]
) -> ProfileOutcome {
  guard let isa = scriptISA(arch) else {
    return ProfileOutcome(status: .notVerified, capture: "-", log: "-")
  }
  let script = URL(fileURLWithPath: tarwinRoot)
    .appendingPathComponent("tarwin-hv/tests/StageTwoHarness/run.sh").path
  let captureDirectory = URL(fileURLWithPath: output).appendingPathComponent("captures")
  let faultSuffix = fault.map { "-" + $0 } ?? ""
  let logURL = URL(fileURLWithPath: output)
    .appendingPathComponent("\(arch)-\(profile)\(faultSuffix).runner.log")
  guard FileManager.default.createFile(atPath: logURL.path, contents: nil),
    let log = try? FileHandle(forWritingTo: logURL)
  else {
    return ProfileOutcome(status: .notVerified, capture: "-", log: logURL.path)
  }
  defer { try? log.close() }

  var childEnvironment = environment
  childEnvironment["SWIFT_TOOLCHAIN"] = toolchain
  childEnvironment["CAPTURE_DIR"] = captureDirectory.path
  if let fault { childEnvironment["STORAGE_FAULT"] = fault }
  let timeout = environment["TARWIN_QEMU_TIMEOUT_SECONDS"].flatMap(TimeInterval.init) ?? 600
  let run = runControlledProcess(
    executable: nice,
    arguments: matrixHarnessArguments(swiftq: swiftq, shell: shell, script: script, isa: isa, profile: profile),
    environment: childEnvironment,
    nullInput: FileHandle.nullDevice,
    output: log,
    timeout: timeout > 0 ? timeout : 600)
  let captureName = fault == "payload"
    ? "\(isa)-\(profile)-payload-fault.uart" : "\(isa)-\(profile).uart"
  let capture = captureDirectory.appendingPathComponent(captureName)
  let capturePath = FileManager.default.fileExists(atPath: capture.path) ? capture.path : "-"
  let captureExists = FileManager.default.fileExists(atPath: capture.path)
  return ProfileOutcome(
    status: matrixProfileStatus(
      expired: run.expired, termination: run.termination, captureExists: captureExists),
    capture: capturePath, log: logURL.path)
}

func writeMatrixReport(_ rows: [(MatrixCase, MatrixStatus, String, String)], to url: URL) throws {
  var text = "arch\tcase\tstatus\tcapture\trunner-log\n"
  for (row, status, capture, log) in rows {
    text += [
      row.arch, row.key, status.rawValue, capture, log,
    ].joined(separator: "\t") + "\n"
  }
  try text.write(to: url, atomically: true, encoding: .utf8)
}

// Returns zero only when every planned row actually executed and passed, one
// when an executed diagnostic failed and two when evidence is missing or an
// implementation boundary kept a planned row from executing.
public func runQemuMatrix(tarwinRoot: String, output: String) -> Int32 {
  let fileManager = FileManager.default
  var isDirectory: ObjCBool = false
  guard fileManager.fileExists(atPath: tarwinRoot, isDirectory: &isDirectory), isDirectory.boolValue,
    !fileManager.fileExists(atPath: output)
  else {
    print("usage: tarwin-qemu-matrix <tarwin-root> <new-output-directory>")
    return 2
  }
  let outputURL = URL(fileURLWithPath: output)
  let captures = outputURL.appendingPathComponent("captures")
  do {
    try fileManager.createDirectory(at: captures, withIntermediateDirectories: true)
  } catch {
    print("cannot create output directory: \(error.localizedDescription)")
    return 2
  }

  let environment = ProcessInfo.processInfo.environment
  let toolchain = findToolchain(environment)
  let nice = executableInPath("nice", path: environment["PATH"] ?? "")
  let shell = executableInPath("sh", path: environment["PATH"] ?? "")
  let swiftq = matrixSwiftQCommand(environment: environment)
  var qemus: [String: String] = [:]
  for arch in Set(matrixCases().map(\.arch)) {
    if let name = qemuExecutable(arch), let path = executableInPath(name, path: environment["PATH"] ?? "") {
      qemus[arch] = path
    }
  }

  var outcomes: [ProfileNeed: ProfileOutcome] = [:]
  let profiles = Set(matrixCases().map {
    ProfileNeed(arch: $0.arch, profile: $0.profile, fault: $0.fault)
  })
  for need in profiles {
    guard toolchain != nil, nice != nil, shell != nil, swiftq != nil, qemus[need.arch] != nil else {
      outcomes[need] = ProfileOutcome(status: .notVerified, capture: "-", log: "-")
      continue
    }
    outcomes[need] = runProfile(
      tarwinRoot: tarwinRoot, output: output, arch: need.arch, profile: need.profile,
      fault: need.fault, toolchain: toolchain!, nice: nice!, shell: shell!, swiftq: swiftq!, environment: environment)
  }

  let rows = matrixCases().map { row in
    let outcome = outcomes[ProfileNeed(arch: row.arch, profile: row.profile, fault: row.fault)]
    return (row, outcome?.status ?? .notVerified, outcome?.capture ?? "-", outcome?.log ?? "-")
  }
  do {
    try writeMatrixReport(rows, to: outputURL.appendingPathComponent("matrix.tsv"))
  } catch {
    print("cannot write matrix report: \(error.localizedDescription)")
    return 2
  }
  for (row, status, _, _) in rows {
    print("\(status == .pass ? "PASS" : (status == .fail ? "FAIL" : "NOT VERIFIED"))\t\(row.arch)\t\(row.key)")
  }
  if toolchain == nil { print("NOT VERIFIED\tall\tcomplete Swift Embedded toolchain discovery") }
  if nice == nil { print("NOT VERIFIED\tall\tnice discovery") }
  if shell == nil { print("NOT VERIFIED\tall\tsh discovery") }
  if swiftq == nil { print("NOT VERIFIED\tall\tswiftq discovery") }
  for arch in Set(matrixCases().map(\.arch)).sorted() where qemus[arch] == nil {
    print("NOT VERIFIED\t\(arch)\t\(qemuExecutable(arch) ?? "qemu") discovery")
  }
  return matrixExitStatus(rows.map(\.1))
}
