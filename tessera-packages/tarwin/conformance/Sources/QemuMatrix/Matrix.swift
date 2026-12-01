import Foundation

struct MatrixCase: Equatable {
  let arch, key, profile: String
}

// These are emulator-development rows, not §34 acceptance keys. A row passes
// only after the corresponding freestanding diagnostic process exits cleanly;
// the runner never converts a host unit test or a missing emulator into one.
func matrixCases() -> [MatrixCase] {
  var rows: [MatrixCase] = []
  for (arch, irq) in [("aarch64", true), ("x64", false), ("rv64", true)] {
    rows.append(MatrixCase(arch: arch, key: "development.hv.stage-two", profile: "probe"))
    rows.append(MatrixCase(arch: arch, key: "development.memory.allocator", profile: "kernel"))
    rows.append(MatrixCase(arch: arch, key: "development.sched.boot-cpu", profile: "kernel"))
    rows.append(MatrixCase(arch: arch, key: "development.platform.console", profile: "kernel"))
    if irq {
      rows.append(MatrixCase(arch: arch, key: "development.hv.interrupt-timer", profile: "irq"))
    }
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
  for directory in path.split(separator: ":", omittingEmptySubsequences: true) {
    let file = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
    if FileManager.default.isExecutableFile(atPath: file) { return file }
  }
  return nil
}

func validToolchain(_ directory: String) -> Bool {
  ["swift", "swiftc", "clang", "ld.lld"].allSatisfy { name in
    FileManager.default.isExecutableFile(
      atPath: URL(fileURLWithPath: directory).appendingPathComponent(name).path)
  }
}

func findToolchain(_ environment: [String: String]) -> String? {
  if let configured = environment["SWIFT_TOOLCHAIN"], validToolchain(configured) {
    return configured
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
}

struct ProfileOutcome {
  let passed: Bool
  let capture: String
  let log: String
}

private func runProfile(
  tarwinRoot: String, output: String, arch: String, profile: String, toolchain: String,
  environment: [String: String]
) -> ProfileOutcome {
  guard let isa = scriptISA(arch) else {
    return ProfileOutcome(passed: false, capture: "-", log: "-")
  }
  let script = URL(fileURLWithPath: tarwinRoot)
    .appendingPathComponent("tarwin-hv/tests/StageTwoHarness/run.sh").path
  let captureDirectory = URL(fileURLWithPath: output).appendingPathComponent("captures")
  let logURL = URL(fileURLWithPath: output).appendingPathComponent("\(arch)-\(profile).runner.log")
  guard FileManager.default.createFile(atPath: logURL.path, contents: nil),
    let log = try? FileHandle(forWritingTo: logURL)
  else {
    return ProfileOutcome(passed: false, capture: "-", log: logURL.path)
  }
  defer { try? log.close() }

  let child = Process()
  child.executableURL = URL(fileURLWithPath: "/bin/sh")
  child.arguments = [script, isa, profile]
  var childEnvironment = environment
  childEnvironment["SWIFT_TOOLCHAIN"] = toolchain
  childEnvironment["CAPTURE_DIR"] = captureDirectory.path
  child.environment = childEnvironment
  child.standardInput = FileHandle.nullDevice
  child.standardOutput = log
  child.standardError = log
  do { try child.run() } catch {
    return ProfileOutcome(passed: false, capture: "-", log: logURL.path)
  }

  let timeout = environment["TARWIN_QEMU_TIMEOUT_SECONDS"].flatMap(TimeInterval.init) ?? 600
  let deadline = Date().addingTimeInterval(timeout > 0 ? timeout : 600)
  var expired = false
  while child.isRunning {
    if Date() >= deadline {
      expired = true
      child.terminate()
      break
    }
    Thread.sleep(forTimeInterval: 0.05)
  }
  child.waitUntilExit()
  let capture = captureDirectory.appendingPathComponent("\(isa)-\(profile).uart")
  let capturePath = FileManager.default.fileExists(atPath: capture.path) ? capture.path : "-"
  return ProfileOutcome(
    passed: !expired && child.terminationReason == .exit && child.terminationStatus == 0,
    capture: capturePath, log: logURL.path)
}

func writeMatrixReport(_ rows: [(MatrixCase, Bool, String, String)], to url: URL) throws {
  var text = "arch\tcase\tstatus\tcapture\trunner-log\n"
  for (row, passed, capture, log) in rows {
    text += [
      row.arch, row.key, passed ? "pass" : "not-verified", capture, log,
    ].joined(separator: "\t") + "\n"
  }
  try text.write(to: url, atomically: true, encoding: .utf8)
}

// Returns zero only when every planned row actually executed and passed.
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
  var qemus: [String: String] = [:]
  for arch in Set(matrixCases().map(\.arch)) {
    if let name = qemuExecutable(arch), let path = executableInPath(name, path: environment["PATH"] ?? "") {
      qemus[arch] = path
    }
  }

  var outcomes: [ProfileNeed: ProfileOutcome] = [:]
  let profiles = Set(matrixCases().map { ProfileNeed(arch: $0.arch, profile: $0.profile) })
  for need in profiles {
    guard toolchain != nil, qemus[need.arch] != nil else {
      outcomes[need] = ProfileOutcome(passed: false, capture: "-", log: "-")
      continue
    }
    outcomes[need] = runProfile(
      tarwinRoot: tarwinRoot, output: output, arch: need.arch, profile: need.profile,
      toolchain: toolchain!, environment: environment)
  }

  let rows = matrixCases().map { row in
    let outcome = outcomes[ProfileNeed(arch: row.arch, profile: row.profile)]
    return (row, outcome?.passed ?? false, outcome?.capture ?? "-", outcome?.log ?? "-")
  }
  do {
    try writeMatrixReport(rows, to: outputURL.appendingPathComponent("matrix.tsv"))
  } catch {
    print("cannot write matrix report: \(error.localizedDescription)")
    return 2
  }
  for (row, passed, _, _) in rows {
    print("\(passed ? "PASS" : "NOT VERIFIED")\t\(row.arch)\t\(row.key)")
  }
  if toolchain == nil { print("NOT VERIFIED\tall\tcomplete Swift Embedded toolchain discovery") }
  for arch in Set(matrixCases().map(\.arch)).sorted() where qemus[arch] == nil {
    print("NOT VERIFIED\t\(arch)\t\(qemuExecutable(arch) ?? "qemu") discovery")
  }
  return rows.allSatisfy { $0.1 } && toolchain != nil && qemus.count == 3 ? 0 : 1
}
