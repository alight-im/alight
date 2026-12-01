import Foundation
import Testing

@testable import Acceptance

@Test func qemuSuiteInventoryCoversAllThreeArchitecturesWithoutHardwareAssumptions() throws {
  for arch in ["aarch64", "x64", "rv64"] {
    let row = "qemu-suite\t\(arch)\tvirt-\(arch)\ttrain-abc"
    let ref = try #require(qemuSuiteReference(row))
    #expect(ref.row == row)
    #expect(ref.target == .qemuSuite && ref.arch == arch)
    let keys = samples(ref).map(\.key)
    #expect(keys.contains("objects.types-rights-signals"))
    #expect(keys.contains("syscall.continuous-fuzz"))
    #expect(keys.contains("sched.kernel-floating-point"))
    #expect(keys.contains("limits.vcpus"))
    #expect(keys.contains("hv.nested"))
    #expect(keys.contains("hv.reject-nested"))
    #expect(keys.contains("hv.confidential-attestation"))
    #expect(keys.contains("hv.reject-confidential"))
    #expect(!keys.contains(roleKey))
    #expect(samples(ref).allSatisfy { $0.system == "tarwin" && $0.trial == 1 })
  }
  let x64 = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt\ttrain"))
  #expect(samples(x64).map(\.key).contains("hv.vmx-ept"))
  #expect(samples(x64).map(\.key).contains("hv.svm-npt"))
  #expect(qemuSuiteReference("qemu\taarch64\tvirt\ttrain") == nil)
  #expect(qemuSuiteReference("qemu-suite\tarmv7\tvirt\ttrain") == nil)
  #expect(qemuSuiteReference("qemu-suite\tx64\tvirt.definitions.tsv\ttrain") == nil)

  let definitions = requiredDefinitions(x64)
  #expect(definitions.contains("limit\tlimits.probe-instructions\tmaximum\t1000000\t-\tworst-case-instructions\n"))
  #expect(!definitions.contains("budget\t"))
}

@Test func sealedQemuSuiteArchiveCanPassWithoutBecomingPhysicalEvidence() throws {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let root = base.appendingPathComponent("archive")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: base) }
  let refs = try ["aarch64", "x64", "rv64"].map {
    try #require(qemuSuiteReference("qemu-suite\t\($0)\tvirt-\($0)\ttrain1"))
  }
  let inventory = base.appendingPathComponent("inventory")
  try Data((refs.map(\.row).joined(separator: "\n") + "\n").utf8).write(to: inventory)
  let args = ["--qemu-suites", inventory.path, root.path]
  let id = try #require(archiveID(root.path, refs, create: true))
  for ref in refs {
    for sample in samples(ref) {
      let url = root.appendingPathComponent(ref.serial).appendingPathComponent(sample.stem)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let row = [
        "26.11.1", "qemu-suite", ref.arch, ref.serial, sample.key, sample.system, ref.tarwin,
        String(sample.trial), "pass",
      ]
      try Data(row.joined(separator: "\t").utf8).write(to: url.appendingPathExtension("tsv"))
      try Data("synthetic unit-test capture only".utf8).write(to: url.appendingPathExtension("log"))
    }
    #expect(collect("/usr/bin/true", root.path, ref, id))
  }
  #expect(run(args) == 0)
  #expect(run(["--qemu", inventory.path, root.path]) != 0)
  #expect(run([inventory.path, root.path]) != 0)
}

@Test func missingQemuSuiteArchitectureBlocksAndNamesItsCases() throws {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let root = base.appendingPathComponent("archive")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: base) }
  let ref = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt-x64\ttrain1"))
  let inventory = base.appendingPathComponent("inventory")
  try Data((ref.row + "\n").utf8).write(to: inventory)
  _ = try #require(archiveID(root.path, [ref], create: true))
  #expect(run(["--qemu-suites", inventory.path, root.path]) == 1)
}
