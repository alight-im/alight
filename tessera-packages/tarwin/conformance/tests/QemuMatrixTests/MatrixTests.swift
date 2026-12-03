import Foundation
import ProcessControl
import Testing

@testable import QemuMatrix

@Test func matrixCoversEveryDevelopmentDiagnosticOnThreeQemuArchitectures() {
  let rows = matrixCases()
  #expect(rows.count == 21)
  #expect(Set(rows.map(\.arch)) == ["aarch64", "x64", "rv64"])
  for arch in ["aarch64", "x64", "rv64"] {
    let keys = rows.filter { $0.arch == arch }.map(\.key)
    #expect(keys.contains("development.hv.stage-two"))
    #expect(keys.contains("development.memory.allocator"))
    #expect(keys.contains("development.sched.boot-cpu"))
    #expect(keys.contains("development.platform.console"))
    #expect(keys.contains("development.hv.interrupt-timer"))
    #expect(keys.contains("development.storage.trfs-intact-page"))
    #expect(keys.contains("development.storage.trfs-payload-fault-rejection"))
  }
  #expect(rows.contains(MatrixCase(arch: "aarch64", key: "development.hv.interrupt-timer", profile: "irq")))
  #expect(rows.contains(MatrixCase(arch: "x64", key: "development.hv.interrupt-timer", profile: "irq")))
  #expect(rows.contains(MatrixCase(arch: "rv64", key: "development.hv.interrupt-timer", profile: "irq")))
  #expect(qemuExecutable("aarch64") == "qemu-system-aarch64")
  #expect(qemuExecutable("x64") == "qemu-system-x86_64")
  #expect(qemuExecutable("rv64") == "qemu-system-riscv64")
  #expect(scriptISA("aarch64") == "arm")
  #expect(
    rows.contains(
      MatrixCase(
        arch: "rv64", key: "development.storage.trfs-payload-fault-rejection", profile: "storage",
        fault: "payload")))
}

@Test func toolchainDiscoveryRequiresTheCompleteFreestandingDriverSet() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let bin = root.appendingPathComponent("bin")
  try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
  for name in ["swift", "swiftc", "clang"] {
    let path = bin.appendingPathComponent(name).path
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: path))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
  }
  #expect(!validToolchain(bin.path))
  let lld = bin.appendingPathComponent("ld.lld").path
  try Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: lld))
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lld)
  #expect(!validToolchain(bin.path))
  let objcopy = bin.appendingPathComponent("llvm-objcopy").path
  try Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: objcopy))
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: objcopy)
  #expect(validToolchain(bin.path))
  #expect(findToolchain(["PATH": bin.path]) == bin.path)
  #expect(findToolchain(["SWIFT_TOOLCHAIN": bin.path, "PATH": "/definitely-missing"]) == bin.path)
  #expect(findToolchain(["SWIFT_TOOLCHAIN": "/definitely-missing", "PATH": bin.path]) == nil)
  #expect(findToolchain(["PATH": "/definitely-missing"]) == nil)
}


@Test func stageTwoHarnessIsSubmittedToTheCompileQueue() throws {
  #expect(
    matrixHarnessArguments(
      swiftq: "swiftq", shell: "sh", script: "run.sh", isa: "arm", profile: "kernel")
      == ["-n", "10", "swiftq", "run", "sh", "run.sh", "arm", "kernel"])

  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let queue = root.appendingPathComponent("swiftq").path
  try Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: queue))
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: queue)
  #expect(matrixSwiftQCommand(environment: ["PATH": root.path]) == queue)
  #expect(matrixSwiftQCommand(environment: ["PATH": root.path, "TARWIN_SWIFTQ": "swiftq"]) == queue)
  #expect(matrixSwiftQCommand(environment: ["PATH": root.path, "TARWIN_SWIFTQ": queue]) == queue)
  #expect(matrixSwiftQCommand(environment: ["PATH": root.path, "TARWIN_SWIFTQ": "missing-swiftq"]) == nil)
  #expect(matrixSwiftQCommand(environment: ["PATH": "", "TARWIN_SWIFTQ": queue]) == queue)
}


@Test func matrixStatusesSeparateFailureFromMissingEvidence() {
  #expect(matrixProfileStatus(expired: false, termination: .exit(0), captureExists: true) == .pass)
  #expect(matrixProfileStatus(expired: false, termination: .exit(0), captureExists: false) == .notVerified)
  #expect(matrixProfileStatus(expired: false, termination: .exit(2), captureExists: false) == .notVerified)
  #expect(matrixProfileStatus(expired: false, termination: .spawnFailed(1), captureExists: false) == .notVerified)
  #expect(matrixProfileStatus(expired: false, termination: .exit(1), captureExists: false) == .fail)
  #expect(matrixProfileStatus(expired: false, termination: .signaled(9), captureExists: false) == .fail)
  #expect(matrixProfileStatus(expired: true, termination: .exit(0), captureExists: true) == .fail)

  #expect(matrixExitStatus([.pass, .pass]) == 0)
  #expect(matrixExitStatus([.pass, .fail, .notVerified]) == 1)
  #expect(matrixExitStatus([.pass, .notVerified]) == 2)
  #expect(matrixExitStatus([]) == 2)
}

@Test func matrixReportIsMachineReadableAndDoesNotOverclaim() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let report = root.appendingPathComponent("matrix.tsv")
  let row = MatrixCase(arch: "x64", key: "development.hv.stage-two", profile: "probe")
  try writeMatrixReport([(row, .notVerified, "-", "runner.log")], to: report)
  let text = try String(contentsOf: report, encoding: .utf8)
  #expect(text == "arch\tcase\tstatus\tcapture\trunner-log\nx64\tdevelopment.hv.stage-two\tnot-verified\t-\trunner.log\n")
}

// The storage profile is part of the three-ISA matrix, so its fixture build
// cannot be macOS-only or omit the digest implementation used by EarlyVolume.
@Test func storageGuestBuildIsPortableAndContainsTheDigestImplementation() throws {
  let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // QemuMatrixTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
    .deletingLastPathComponent()  // tarwin
  let script = root.appendingPathComponent("tarwin-hv/tests/DebugGuest/build.sh")
  let text = try String(contentsOf: script, encoding: .utf8)
  let early = try #require(
    text.components(separatedBy: .newlines).first { $0.contains("emit EarlyVolume") })
  #expect(early.contains("SnapshotVolume.swift"))
  #expect(early.contains("ScopedLookup.swift"))
  #expect(early.contains("SHA256.swift"))
  #expect(!text.contains("xcrun --sdk macosx"))
  #expect(text.contains("HOST_SWIFTC"))
}
