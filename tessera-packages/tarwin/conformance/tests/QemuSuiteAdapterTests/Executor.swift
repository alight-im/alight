import Foundation
import Testing

#if os(Linux)
  import Glibc
#else
  import Darwin
#endif

import QemuExecutionEvidence
@testable import QemuSuiteAdapter

private func makeTranscript(
  id: UUID, arch: String, build: String, planText: String, definitionsText: String,
  keys: [String], completion: String = "complete", machineProcessors: Int = 4,
  startedProcessors: Int = 4
) -> String {
  var text = qemuSuiteProtocolHeader + "\n"
    + "collection\t" + id.uuidString + "\n"
    + "arch\t" + arch + "\n"
    + "build\t" + build + "\n"
    + "plan-sha256\t" + sha256Hex(Data(planText.utf8)) + "\n"
    + "definitions-sha256\t" + sha256Hex(Data(definitionsText.utf8)) + "\n"
    + "machine-processors\t" + String(machineProcessors) + "\n"
    + "started-processors\t" + String(startedProcessors) + "\n"
    + "begin\ttarwin-qemu-suite\n"
  for key in keys {
    let capture = "capture for " + key
    text += "case-begin\t" + key + "\tpass\t" + String(capture.utf8.count) + "\n"
      + capture + "\ncase-end\t" + key + "\n"
  }
  // The shell heredoc supplies the protocol's terminating LF after the
  // interpolated line; adding one here would produce trailing noise.
  return text + "end\ttarwin-qemu-suite\t" + completion
}

private func writeFakeQEMU(directory: URL, arch: String, transcript: String, exitCode: Int = 0) throws -> String {
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let name = [
    "aarch64": "qemu-system-aarch64", "x64": "qemu-system-x86_64",
    "rv64": "qemu-system-riscv64",
  ][arch]!
  let url = directory.appendingPathComponent(name)
  let quotedTranscript = transcript.replacingOccurrences(of: "'", with: "'\\''")
  let script = """
    #!/bin/sh
    serial=
    accelerator=
    previous=
    for argument in "$@"; do
      if [ "$previous" = "-serial" ]; then
        serial=${argument#file:}
      fi
      if [ "$previous" = "-accel" ]; then
        accelerator=$argument
      fi
      previous=$argument
    done
    if [ -z "$serial" ] || [ "$accelerator" != "kvm" ]; then exit 3; fi
    printf '%s\\n' '\(quotedTranscript)' > "$serial"
    exit \(exitCode)
    """
  try Data(script.utf8).write(to: url)
  #expect(chmod(url.path, 0o755) == 0)
  return url.path
}

private func adapterFixture(
  transcriptArch: String = "x64", completion: String = "complete", qemuExitCode: Int = 0,
  machineProcessors: Int = 4, startedProcessors: Int = 4
) throws -> (
  root: URL, cleanup: URL, arguments: [String], environment: [String: String], keys: [String]
) {
  let cleanup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let root = cleanup.appendingPathComponent("evidence")
  let images = cleanup.appendingPathComponent("images")
  let bin = cleanup.appendingPathComponent("bin")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)

  let arch = "x64"
  let serial = "serial1"
  let build = "train1"
  let keys = ["ipc.channel", "hv.reject-nested", "hv.reject-confidential", "hv.vmx-ept"]
  let planText = keys.map { $0 + "\ttarwin\t1" }.joined(separator: "\n") + "\n"
  let id = UUID()
  let definitionsText = "tarwin-conformance-definitions\tv8\t26.11.1\t" + id.uuidString + "\n"
    + keys.map { "case\t" + $0 }.joined(separator: "\n") + "\n"
  let planURL = root.appendingPathComponent(serial + ".plan.tsv")
  try Data(planText.utf8).write(to: planURL)
  try Data(definitionsText.utf8).write(to: root.appendingPathComponent(serial + ".definitions.tsv"))
  try Data("test image".utf8).write(to: images.appendingPathComponent(build + "." + arch + ".elf"))
  let machineText = "tarwin-qemu-machine\tv1\nnested\tno\nconfidential\tno\nbackend\tvmx\nend\ttarwin-qemu-machine\n"
  try Data(machineText.utf8).write(
    to: images.appendingPathComponent(build + "." + arch + "." + serial + ".machine.tsv"))

  let transcript = makeTranscript(
    id: id, arch: transcriptArch, build: build, planText: planText,
    definitionsText: definitionsText, keys: keys, completion: completion,
    machineProcessors: machineProcessors, startedProcessors: startedProcessors)
  _ = try writeFakeQEMU(directory: bin, arch: arch, transcript: transcript, exitCode: qemuExitCode)
  var environment = ProcessInfo.processInfo.environment
  environment["PATH"] = bin.path + ":" + (environment["PATH"] ?? "")
  environment["TARWIN_QEMU_SUITE_IMAGE_DIR"] = images.path
  environment["TARWIN_QEMU_TIMEOUT_SECONDS"] = "5"
  return (
    root, cleanup, [arch, serial, build, "", root.path, planURL.path], environment, keys
  )
}

@Test func adapterExecutesQEMUAndWritesOnlyGuestReportedEvidence() throws {
  let fixture = try adapterFixture()
  defer { try? FileManager.default.removeItem(at: fixture.cleanup) }
  #expect(runQemuSuiteAdapter(arguments: fixture.arguments, environment: fixture.environment) == 0)
  for key in fixture.keys {
    let stem = fixture.root.appendingPathComponent("serial1").appendingPathComponent(key)
      .appendingPathComponent("tarwin-1")
    let row = try String(contentsOf: stem.appendingPathExtension("tsv"), encoding: .utf8)
    #expect(
      row == "26.11.1\tqemu-suite\tx64\tserial1\t" + key + "\ttarwin\ttrain1\t1\tpass\n")
    #expect(
      try String(contentsOf: stem.appendingPathExtension("log"), encoding: .utf8)
        == "capture for " + key)
  }
  let qemu = fixture.root.appendingPathComponent("serial1/qemu")
  for name in ["execution.tsv", "machine.tsv", "serial.log", "process.log"] {
    #expect(FileManager.default.fileExists(atPath: qemu.appendingPathComponent(name).path))
  }
  let executionText = try String(contentsOf: qemu.appendingPathComponent("execution.tsv"), encoding: .utf8)
  let collectionID = try #require(
    UUID(uuidString: executionText.components(separatedBy: "\n")[1].components(separatedBy: "\t")[1]))
  let execution = QemuExecutionEvidenceFormat.parse(
    executionText, collection: collectionID, arch: "x64", serial: "serial1",
    build: "train1", nested: false, confidential: false, backend: "vmx")
  #expect(execution?.machineProcessors == 4)
  #expect(execution?.accelerator == "kvm")
}

@Test func adapterRejectsAFailedEmulatorEvenWhenTheSerialTranscriptIsComplete() throws {
  let fixture = try adapterFixture(qemuExitCode: 17)
  defer { try? FileManager.default.removeItem(at: fixture.cleanup) }
  #expect(runQemuSuiteAdapter(arguments: fixture.arguments, environment: fixture.environment) == 1)
  #expect(
    !FileManager.default.fileExists(
      atPath: fixture.root.appendingPathComponent("serial1/ipc.channel/tarwin-1.tsv").path))
  #expect(
    !FileManager.default.fileExists(
      atPath: fixture.root.appendingPathComponent("serial1/qemu/execution.tsv").path))
}

@Test func adapterRejectsATranscriptBoundToAnotherArchitectureBeforeWritingEvidence() throws {
  let fixture = try adapterFixture(transcriptArch: "rv64")
  defer { try? FileManager.default.removeItem(at: fixture.cleanup) }
  #expect(runQemuSuiteAdapter(arguments: fixture.arguments, environment: fixture.environment) == 1)
  #expect(
    !FileManager.default.fileExists(
      atPath: fixture.root.appendingPathComponent("serial1/ipc.channel/tarwin-1.tsv").path))
}

@Test func incompleteTranscriptsDoNotBecomeACompletedCollection() throws {
  let fixture = try adapterFixture(completion: "incomplete")
  defer { try? FileManager.default.removeItem(at: fixture.cleanup) }
  #expect(runQemuSuiteAdapter(arguments: fixture.arguments, environment: fixture.environment) == 1)
  // The completed frames remain as diagnostic captures, but the nonzero adapter
  // exit prevents the controller from sealing them as a complete collection.
  #expect(
    FileManager.default.fileExists(
      atPath: fixture.root.appendingPathComponent("serial1/ipc.channel/tarwin-1.tsv").path))
}

@Test func adapterRejectsPartialProcessorStartBeforeWritingEvidence() throws {
  let partial = try adapterFixture(startedProcessors: 3)
  defer { try? FileManager.default.removeItem(at: partial.cleanup) }
  #expect(runQemuSuiteAdapter(arguments: partial.arguments, environment: partial.environment) == 1)
  #expect(
    !FileManager.default.fileExists(
      atPath: partial.root.appendingPathComponent("serial1/ipc.channel/tarwin-1.tsv").path))
  #expect(
    !FileManager.default.fileExists(
      atPath: partial.root.appendingPathComponent("serial1/qemu/execution.tsv").path))

  let wrongCount = try adapterFixture(machineProcessors: 3, startedProcessors: 3)
  defer { try? FileManager.default.removeItem(at: wrongCount.cleanup) }
  #expect(runQemuSuiteAdapter(arguments: wrongCount.arguments, environment: wrongCount.environment) == 1)
  #expect(
    !FileManager.default.fileExists(
      atPath: wrongCount.root.appendingPathComponent("serial1/ipc.channel/tarwin-1.tsv").path))
}

@Test func adapterRequiresMachineDescriptionToMatchTheSealedPlan() throws {
  let fixture = try adapterFixture()
  defer { try? FileManager.default.removeItem(at: fixture.cleanup) }
  let mismatched = "tarwin-qemu-machine\tv1\nnested\tyes\nconfidential\tno\nbackend\tvmx\nend\ttarwin-qemu-machine\n"
  try Data(mismatched.utf8).write(
    to: fixture.cleanup.appendingPathComponent("images/train1.x64.serial1.machine.tsv"))
  #expect(runQemuSuiteAdapter(arguments: fixture.arguments, environment: fixture.environment) == 2)
  #expect(
    !FileManager.default.fileExists(
      atPath: fixture.root.appendingPathComponent("serial1/qemu/serial.log").path))
}
