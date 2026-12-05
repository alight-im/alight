import Foundation
import Testing

/// Behavioral tests of the CPU bring-up wrapper. Fixture owner probes and
/// fixture QEMU binaries let the wrapper's architecture mapping, evidence
/// preservation and failure propagation run without compiling or starting a
/// machine.
@Suite struct CpuScenarioTests {
  private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func write(_ text: String, executable: Bool = false, at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    if executable {
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
  }

  private func fixture() throws -> (script: URL, output: URL, cleanup: () throws -> Void) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let harness = root.appendingPathComponent("tessera-packages/tarwin/conformance/e2e")
    try FileManager.default.createDirectory(at: harness, withIntermediateDirectories: true)
    for name in ["cpu-scenarios.sh", "toolchain.sh"] {
      try FileManager.default.copyItem(
        at: packageRoot.appendingPathComponent(name), to: harness.appendingPathComponent(name))
    }
    // toolchain.sh sources the compile-queue helper beside the harness's
    // parent, exactly where the production tree holds it.
    try FileManager.default.copyItem(
      at: packageRoot.deletingLastPathComponent().appendingPathComponent("swiftq.sh"),
      to: root.appendingPathComponent("tessera-packages/tarwin/conformance/swiftq.sh"))
    let owner = """
      #!/bin/sh
      printf 'probe=%s\\n' "$0"
      printf 'work=%s\\n' "${TARWIN_E2E_CPU_WORK:-missing}"
      """
    try write(
      owner,
      executable: true,
      at: root.appendingPathComponent(
        "tessera-packages/tarwin/tarwin-arch-aarch64/tests/SecondaryEntryProbe/run.sh"))
    try write(
      owner,
      executable: true,
      at: root.appendingPathComponent(
        "tessera-packages/tarwin/tarwin-arch-x64/tests/IPIProbe/run.sh"))
    try write(
      owner,
      executable: true,
      at: root.appendingPathComponent(
        "tessera-packages/tarwin/tarwin-arch-rv64/tests/IPIProbe/run.sh"))

    let fakebin = root.appendingPathComponent("fakebin")
    let qemu = """
      #!/bin/sh
      if [ "${1:-}" = --version ]; then
        printf '%s\\n' 'QEMU emulator version 10.2.0'
        exit 0
      fi
      exit 0
      """
    for name in ["qemu-system-aarch64", "qemu-system-x86_64", "qemu-system-riscv64"] {
      try write(qemu, executable: true, at: fakebin.appendingPathComponent(name))
    }
    for name in ["clang", "ld.lld"] {
      try write("#!/bin/sh\nexit 0\n", executable: true, at: fakebin.appendingPathComponent(name))
    }
    let output = root.appendingPathComponent("cpu-validation")
    let cleanup: () throws -> Void = { try? FileManager.default.removeItem(at: root) }
    return (harness.appendingPathComponent("cpu-scenarios.sh"), output, cleanup)
  }

  private func run(
    script: URL, output: URL, arguments: [String], environment: [String: String] = [:]
  ) throws -> (status: Int32, output: String, error: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["bash", script.path, output.path] + arguments
    var processEnvironment = ProcessInfo.processInfo.environment
    processEnvironment["EMBEDDED_SWIFTC"] = "/bin/true"
    processEnvironment["TARWIN_E2E_LIVE_TREE"] = "1"
    let fakebin = script.deletingLastPathComponent()
      .appendingPathComponent("../../../../fakebin").standardizedFileURL
    processEnvironment["PATH"] = fakebin.path + ":" + (processEnvironment["PATH"] ?? "/usr/bin:/bin")
    for (name, value) in environment { processEnvironment[name] = value }
    process.environment = processEnvironment
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    return (
      process.terminationStatus,
      String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
      String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    )
  }

  @Test func theWrapperRunsTheOwnerProbeForTheSelectedArchitectureAndKeepsItsEvidence() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(script: script, output: output, arguments: ["aarch64"])
    #expect(result.status == 0)
    let log = try String(
      contentsOf: output.appendingPathComponent("aarch64/cpu-bringup.log"), encoding: .utf8)
    #expect(log.contains("tarwin-arch-aarch64/tests/SecondaryEntryProbe/run.sh"))
    #expect(log.contains("work=\(output.appendingPathComponent("aarch64").path)"))
    #expect(result.output.contains("CPU bring-up aarch64"))
  }

  @Test func everyDefaultArchitectureMapsToItsOwnOwnerProbe() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(script: script, output: output, arguments: [])
    #expect(result.status == 0)
    let expectations: [(String, String)] = [
      ("aarch64", "tarwin-arch-aarch64/tests/SecondaryEntryProbe/run.sh"),
      ("x64", "tarwin-arch-x64/tests/IPIProbe/run.sh"),
      ("rv64", "tarwin-arch-rv64/tests/IPIProbe/run.sh"),
    ]
    for (architecture, probe) in expectations {
      let log = try String(
        contentsOf: output.appendingPathComponent("\(architecture)/cpu-bringup.log"), encoding: .utf8)
      #expect(log.contains(probe))
    }
  }

  @Test func anOwnerFailureIsNotReportedAsPassingEvidence() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let x64Probe = script.deletingLastPathComponent()
      .appendingPathComponent("../../tarwin-arch-x64/tests/IPIProbe/run.sh")
      .standardizedFileURL
    try write("#!/bin/sh\nprintf '%s\\n' 'owner failed'\nexit 7\n", executable: true, at: x64Probe)
    let result = try run(script: script, output: output, arguments: ["x64"])
    #expect(result.status == 1)
    #expect(result.error.contains("failed or produced no verdict"))
    let log = try String(
      contentsOf: output.appendingPathComponent("x64/cpu-bringup.log"), encoding: .utf8)
    #expect(log.contains("owner failed"))
  }
}
