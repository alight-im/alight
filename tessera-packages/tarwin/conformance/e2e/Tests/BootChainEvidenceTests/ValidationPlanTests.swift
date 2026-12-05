import Foundation
import Testing

/// Behavioral tests of the section 6 validation matrix. The dry-run plan is
/// what the runner executes; the boundary-only rows also let the runner's
/// report behavior be exercised without starting a QEMU machine.
@Suite struct ValidationPlanTests {
  private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func write(_ text: String, at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private func run(
    script: URL? = nil,
    arguments: [String],
    output: URL? = nil,
    environment: [String: String] = [:]
  ) throws -> (status: Int32, output: String, error: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "bash", (script ?? packageRoot.appendingPathComponent("validate-section6.sh")).path,
      (output ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)).path,
    ] + arguments
    var processEnvironment = ProcessInfo.processInfo.environment
    // The matrix fixtures' owner runners build nothing. Keep toolchain
    // discovery out of the shared compiler queue; a real validation run
    // inherits the operator's compiler instead.
    if processEnvironment["EMBEDDED_SWIFTC"] == nil { processEnvironment["EMBEDDED_SWIFTC"] = "/bin/true" }
    for (name, value) in environment { processEnvironment[name] = value }
    process.environment = processEnvironment
    let outputPipe = Pipe()
    let error = Pipe()
    process.standardOutput = outputPipe
    process.standardError = error
    try process.run()
    process.waitUntilExit()
    return (
      process.terminationStatus,
      String(decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
      String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    )
  }

  private func rows(_ output: String) -> [[String]] {
    output.split(separator: "\n", omittingEmptySubsequences: true).map {
      $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }
  }

  /// The validator in a fixture tree at its production relative place, with
  /// just the owner-package files its boundary probes read.
  private func fixture() throws -> (script: URL, output: URL, cleanup: () throws -> Void) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let harness = root.appendingPathComponent("tessera-packages/tarwin/conformance/e2e")
    try FileManager.default.createDirectory(at: harness, withIntermediateDirectories: true)
    for name in ["validate-section6.sh", "toolchain.sh"] {
      try FileManager.default.copyItem(
        at: packageRoot.appendingPathComponent(name),
        to: harness.appendingPathComponent(name))
    }
    // toolchain.sh sources the compile-queue helper beside the harness's
    // parent, exactly where the production tree holds it.
    try FileManager.default.copyItem(
      at: packageRoot.deletingLastPathComponent().appendingPathComponent("swiftq.sh"),
      to: root.appendingPathComponent("tessera-packages/tarwin/conformance/swiftq.sh"))
    // The matrix's owner runner is represented by a script that records its
    // invocation and passes; no machine starts in these tests.
    try write(
      "#!/bin/bash\nmkdir -p \"$1\"\nprintf '%s\\n' \"$2\" >\"$1/architecture\"\n",
      at: harness.appendingPathComponent("recovery-scenarios.sh"))
    try write(
      "#!/bin/bash\nmkdir -p \"$3\"\nprintf '%s\\n' \"$1:$2\" >\"$3/invocation\"\n",
      at: harness.appendingPathComponent("handoff-scenarios.sh"))
    try write(
      "#!/bin/bash\nmkdir -p \"$3\"\nprintf '%s\\n' \"$1:$2\" >\"$3/invocation\"\n",
      at: harness.appendingPathComponent("boot-config-scenarios.sh"))
    try write(
      "#!/bin/bash\nmkdir -p \"$1\"\nprintf '%s\\n' \"${2:-all}\" >\"$1/architecture\"\n",
      at: harness.appendingPathComponent("soft-reboot.sh"))
    try write(
      "#!/bin/bash\nmkdir -p \"$1\"\nprintf '%s\\n' \"${2:-all}\" >\"$1/architecture\"\n",
      at: harness.appendingPathComponent("cpu-scenarios.sh"))
    try write(
      "#!/bin/bash\nmkdir -p \"$1\"\nprintf '%s\\n' \"$2\" >\"$1/architecture\"\n",
      at: harness.appendingPathComponent("check-composition-boundaries.sh"))
    try write(
      "#!/bin/bash\nmkdir -p \"$1\"\nprintf '%s\\n' \"$2\" >\"$1/w0-architecture\"\n",
      at: harness.appendingPathComponent("check-w0-boundaries.sh"))
    try write(
      "#!/bin/sh\n# tarwin-update mention in a comment is not a linked module\nmodules=\"\ntarwin-mm/Sources/TarwinMM\n\"\n",
      at: root.appendingPathComponent(
        "tessera-packages/tessera/build/tarwin-kernel/build-kernel.sh"))
    try write(
      "  aarch64) target=aarch64-none-none-elf ;;\n  rv64) target=riscv64-none-none-eabi ;;\n",
      at: root.appendingPathComponent(
        "tessera-packages/tarwin/tarwin-panic/recovery/RecoveryBootSet/build.sh"))
    try write(
      "# usage: run.sh [aarch64|rv64]\n",
      at: root.appendingPathComponent(
        "tessera-packages/tarwin/tarwin-panic/recovery/RecoveryBootSet/run.sh"))
    let output = root.appendingPathComponent("validation")
    let cleanup: () throws -> Void = {
      try? FileManager.default.removeItem(at: root)
    }
    return (harness.appendingPathComponent("validate-section6.sh"), output, cleanup)
  }

  @Test func thePlanIsFilteredToSelectedArchitecturesAndWellFormed() throws {
    let result = try run(arguments: ["--print-plan", "aarch64", "rv64"])
    #expect(result.status == 0)
    let rows = rows(result.output)
    #expect(!rows.isEmpty)
    var keys = Set<String>()
    for row in rows {
      #expect(row.count == 5)
      #expect(row[2] == "aarch64" || row[2] == "rv64")
      #expect(row[3] == "run" || row[3] == "boundary")
      #expect(!row[4].isEmpty)
      #expect(row[4].rangeOfCharacter(from: CharacterSet(charactersIn: "\t\r\n")) == nil)
      #expect(keys.insert(row.prefix(3).joined(separator: "\t")).inserted)
    }
  }

  @Test func onlySelectsWholeAreas() throws {
    let result = try run(arguments: ["--print-plan", "--only=handoff", "x64"])
    #expect(result.status == 0)
    let rows = rows(result.output)
    #expect(!rows.isEmpty)
    #expect(rows.allSatisfy { $0[0] == "handoff" && $0[2] == "x64" })
  }

  @Test func compositionRowsRunTheBootlessArtifactCheckBeforeMachines() throws {
    let planResult = try run(arguments: ["--print-plan", "--only=composition", "aarch64"])
    #expect(planResult.status == 0)
    let planned = rows(planResult.output)
    #expect(planned.count == 2)
    #expect(planned[0][0] == "composition" && planned[0][1] == "kernel")
    #expect(planned[1][0] == "composition" && planned[1][1] == "signed-w0")
    #expect(planned.allSatisfy { $0[3] == "run" })

    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=composition", "aarch64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    let report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    let reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 2)
    #expect(reportRows[0][0] == "composition" && reportRows[0][1] == "kernel")
    #expect(reportRows[1][0] == "composition" && reportRows[1][1] == "signed-w0")
    #expect(reportRows.allSatisfy { $0[3] == "passed" })
    let invocation = try String(
      contentsOf: output.appendingPathComponent(
        "steps/composition-kernel-aarch64/work/architecture"), encoding: .utf8)
    #expect(invocation.trimmingCharacters(in: .whitespacesAndNewlines) == "aarch64")
    let w0Invocation = try String(
      contentsOf: output.appendingPathComponent(
        "steps/composition-signed-w0-aarch64/work/w0-architecture"), encoding: .utf8)
    #expect(w0Invocation.trimmingCharacters(in: .whitespacesAndNewlines) == "aarch64")
  }

  @Test func anEmptyOrUnknownSelectionIsRefusedBeforeMachinesStart() throws {
    let unknown = try run(arguments: ["--print-plan", "--only=unknown"])
    #expect(unknown.status != 0)
    #expect(!unknown.error.isEmpty)

    let empty = try run(arguments: ["--print-plan", "--only="])
    #expect(empty.status != 0)
    #expect(!empty.error.isEmpty)
  }

  @Test func aBoundaryOnlySelectionWritesItsReportWithoutBooting() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=recovery", "x64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    let report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    let rows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(rows.count == 1)
    #expect(rows[0].count == 5)
    #expect(rows[0][0] == "recovery" && rows[0][1] == "uefi" && rows[0][2] == "x64")
    #expect(rows[0][3] == "implementation-boundary")
    #expect(rows[0][4].contains("recovery-boot-set-probe-has-no-complete-x64-chain"))
  }

  @Test func bootConfigurationRowsRunTheirOwnerForEveryChain() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=boot-config", "rv64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    let report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    let reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 2)
    #expect(reportRows.allSatisfy { $0[0] == "boot-config" && $0[2] == "rv64" && $0[3] == "passed" })
    let soc = try String(
      contentsOf: output.appendingPathComponent(
        "steps/boot-config-soc-rv64/work/invocation"), encoding: .utf8)
    let uefi = try String(
      contentsOf: output.appendingPathComponent(
        "steps/boot-config-uefi-rv64/work/invocation"), encoding: .utf8)
    #expect(soc.trimmingCharacters(in: .whitespacesAndNewlines) == "soc:rv64")
    #expect(uefi.trimmingCharacters(in: .whitespacesAndNewlines) == "uefi:rv64")

    let x64 = try run(
      script: script,
      arguments: ["--print-plan", "--only=boot-config", "x64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(x64.status == 0)
    let x64Rows = rows(x64.output)
    #expect(x64Rows.count == 1)
    #expect(x64Rows[0][0] == "boot-config" && x64Rows[0][1] == "uefi" && x64Rows[0][2] == "x64")
  }

  @Test func handoffRowsRunTheirOwnerForTheRv64UefiChain() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=handoff", "rv64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    let report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    let reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 2)
    #expect(reportRows.allSatisfy { $0[0] == "handoff" && $0[2] == "rv64" && $0[3] == "passed" })
    let soc = try String(
      contentsOf: output.appendingPathComponent(
        "steps/handoff-soc-rv64/work/invocation"), encoding: .utf8)
    let uefi = try String(
      contentsOf: output.appendingPathComponent(
        "steps/handoff-uefi-rv64/work/invocation"), encoding: .utf8)
    #expect(soc.trimmingCharacters(in: .whitespacesAndNewlines) == "soc:rv64")
    #expect(uefi.trimmingCharacters(in: .whitespacesAndNewlines) == "uefi:rv64")
  }

  @Test func aRecoveryRunIsPassedByItsOwnerAndTheUefiBoundaryIsRecorded() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=recovery", "aarch64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    let report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    let reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 2)
    #expect(reportRows[0][0] == "recovery" && reportRows[0][1] == "soc")
    #expect(reportRows[0][3] == "passed")
    #expect(reportRows[1][0] == "recovery" && reportRows[1][1] == "uefi")
    #expect(reportRows[1][3] == "implementation-boundary")
    #expect(reportRows[1][4].contains("recovery-boot-set-probe-has-no-uefi-chain"))
    let invocation = try String(
      contentsOf: output.appendingPathComponent(
        "steps/recovery-soc-aarch64/work/architecture"), encoding: .utf8)
    #expect(invocation.trimmingCharacters(in: .whitespacesAndNewlines) == "aarch64")

    try write(
      "uefi) chain=uefi ;;\n",
      at: script.deletingLastPathComponent()
        .appendingPathComponent("../../tarwin-panic/recovery/RecoveryBootSet/run.sh"))
    let moved = try run(
      script: script,
      arguments: ["--only=recovery", "aarch64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(moved.status == 1)
    let movedReport = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    let movedRows = rows(movedReport).filter { $0.first?.hasPrefix("#") != true }
    #expect(movedRows.count == 2)
    #expect(movedRows[1][3] == "failed")
    #expect(movedRows[1][4].contains("boundary-no-longer-exact"))
  }

  @Test func theX64RecoveryBoundaryMovesOnlyWhenItsWholeChainExists() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=recovery", "x64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    var report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    var reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 1)
    #expect(reportRows[0][0] == "recovery" && reportRows[0][1] == "uefi")
    #expect(reportRows[0][3] == "implementation-boundary")
    #expect(reportRows[0][4].contains("recovery-boot-set-probe-has-no-complete-x64-chain"))

    // An x64 kernel entry alone does not complete a UEFI recovery chain.
    try write(
      "  aarch64|x64) target=x86_64-none-none ;;\n",
      at: script.deletingLastPathComponent()
        .appendingPathComponent("../../tarwin-panic/recovery/RecoveryBootSet/build.sh"))
    let kernelOnly = try run(
      script: script,
      arguments: ["--only=recovery", "x64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(kernelOnly.status == 0)
    report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 1)
    #expect(reportRows[0][3] == "implementation-boundary")

    // With the probe's UEFI chain present as well, the recorded boundary is stale.
    try write(
      "uefi) chain=uefi ;;\n",
      at: script.deletingLastPathComponent()
        .appendingPathComponent("../../tarwin-panic/recovery/RecoveryBootSet/run.sh"))
    let moved = try run(
      script: script,
      arguments: ["--only=recovery", "x64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(moved.status == 1)
    report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 1)
    #expect(reportRows[0][3] == "failed")
    #expect(reportRows[0][4].contains("boundary-no-longer-exact"))
  }

  @Test func cpuBringUpRowsRunTheirArchitectureOwnerProbe() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=cpu-bringup", "x64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    let report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    let reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 1)
    #expect(reportRows[0][0] == "cpu-bringup" && reportRows[0][1] == "probe")
    #expect(reportRows[0][2] == "x64" && reportRows[0][3] == "passed")
    #expect(reportRows[0][4].contains("init-sipi-control-plane-not-production-trampoline"))
    let invocation = try String(
      contentsOf: output.appendingPathComponent(
        "steps/cpu-bringup-probe-x64/work/architecture"), encoding: .utf8)
    #expect(invocation.trimmingCharacters(in: .whitespacesAndNewlines) == "x64")

    let planResult = try run(
      script: script,
      arguments: ["--print-plan", "--only=cpu-bringup"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(planResult.status == 0)
    let planned = rows(planResult.output)
    #expect(planned.count == 3)
    #expect(planned.allSatisfy { $0[0] == "cpu-bringup" && $0[3] == "run" })
  }

  @Test func theSoftRebootProbeBoundaryTracksProductionKernelIntegration() throws {
    let (script, output, cleanup) = try fixture()
    defer { try? cleanup() }
    let result = try run(
      script: script,
      arguments: ["--only=soft-reboot", "aarch64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(result.status == 0)
    var report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    var reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 1)
    #expect(reportRows[0][0] == "soft-reboot" && reportRows[0][1] == "probe")
    #expect(reportRows[0][3] == "passed")
    let invocation = try String(
      contentsOf: output.appendingPathComponent(
        "steps/soft-reboot-probe-aarch64/work/architecture"), encoding: .utf8)
    #expect(invocation.trimmingCharacters(in: .whitespacesAndNewlines) == "aarch64")

    try write(
      "#!/bin/sh\nmodules=\"\ntarwin-update/Sources/TarwinUpdate\n\"\n",
      at: script.deletingLastPathComponent()
        .appendingPathComponent("../../../tessera/build/tarwin-kernel/build-kernel.sh"))
    let moved = try run(
      script: script,
      arguments: ["--only=soft-reboot", "aarch64"],
      output: output,
      environment: ["TARWIN_E2E_LIVE_TREE": "1"])
    #expect(moved.status == 1)
    report = try String(
      contentsOf: output.appendingPathComponent("section6-validation.tsv"), encoding: .utf8)
    reportRows = rows(report).filter { $0.first?.hasPrefix("#") != true }
    #expect(reportRows.count == 1)
    #expect(reportRows[0][3] == "failed")
    #expect(reportRows[0][4].contains("boundary-no-longer-exact"))
  }

}
