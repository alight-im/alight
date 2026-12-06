import Foundation
import Testing

@testable import Acceptance

@Test func qemuSuiteInventoryCoversAllThreeArchitecturesWithDeclaredOptionalFeatures() throws {
  for arch in ["aarch64", "x64", "rv64"] {
    let backend = arch == "x64" ? "\tvmx" : ""
    let row = "qemu-suite\t\(arch)\tvirt-\(arch)\ttrain-abc\tyes\tno" + backend
    let ref = try #require(qemuSuiteReference(row))
    #expect(ref.row == row)
    #expect(ref.target == .qemuSuite && ref.arch == arch)
    let keys = samples(ref).map(\.key)
    #expect(keys.contains("objects.types-rights-signals"))
    #expect(keys.contains("syscall.continuous-fuzz"))
    #expect(keys.contains("sched.kernel-floating-point"))
    #expect(keys.contains("limits.vcpus"))
    #expect(keys.contains("hv.nested"))
    #expect(!keys.contains("hv.reject-nested"))
    #expect(!keys.contains("hv.confidential-attestation"))
    #expect(keys.contains("hv.reject-confidential"))
    #expect(!keys.contains(roleKey))
    #expect(!keys.contains { $0.hasPrefix("storage.native.") })
    #expect(samples(ref).allSatisfy { $0.system == "tarwin" && $0.trial == 1 })
  }
  let unavailable = try #require(qemuSuiteReference("qemu-suite\trv64\tvirt-rv64\ttrain\tno\tno"))
  #expect(!samples(unavailable).map(\.key).contains("hv.nested"))
  #expect(samples(unavailable).map(\.key).contains("hv.reject-nested"))
  let confidential = try #require(qemuSuiteReference("qemu-suite\taarch64\tvirt-arm\ttrain\tno\tyes"))
  #expect(samples(confidential).map(\.key).contains("hv.confidential-attestation"))
  #expect(!samples(confidential).map(\.key).contains("hv.reject-confidential"))
  let vmx = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt\ttrain\tyes\tno\tvmx"))
  #expect(samples(vmx).map(\.key).contains("hv.vmx-ept"))
  #expect(!samples(vmx).map(\.key).contains("hv.svm-npt"))
  let svm = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt\ttrain\tyes\tno\tsvm"))
  #expect(!samples(svm).map(\.key).contains("hv.vmx-ept"))
  #expect(samples(svm).map(\.key).contains("hv.svm-npt"))
  #expect(qemuSuiteReference("qemu-suite\tx64\tvirt\ttrain\tyes\tno") == nil)
  #expect(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tyes\tno\tvmx") == nil)
  #expect(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tmaybe\tno") == nil)
  #expect(qemuSuiteReference("qemu\taarch64\tvirt\ttrain") == nil)
  #expect(qemuSuiteReference("qemu-suite\tarmv7\tvirt\ttrain\tyes\tno") == nil)
  #expect(qemuSuiteReference("qemu-suite\tx64\tvirt.definitions.tsv\ttrain\tyes\tno\tvmx") == nil)

  let unknown = qemuSuiteCases("rv64")
  #expect(!unknown.contains { $0.hasPrefix("storage.native.") })
  #expect(unknown.contains("hv.nested") && unknown.contains("hv.reject-nested"))
  #expect(unknown.contains("hv.confidential-attestation") && unknown.contains("hv.reject-confidential"))
  let definitions = requiredDefinitions(vmx, run: UUID())
  #expect(definitions.contains("limit\tlimits.probe-instructions\tmaximum\t1000000\t-\tworst-case-instructions\n"))
  #expect(!definitions.components(separatedBy: "\n").contains { $0.hasPrefix("budget\t") })
}

@Test func sealedQemuSuiteArchiveCanPassWithoutBecomingPhysicalEvidence() throws {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let root = base.appendingPathComponent("archive")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: base) }
  let refs = try ["aarch64", "x64", "rv64"].map {
    try #require(
      qemuSuiteReference(
        "qemu-suite\t\($0)\tvirt-\($0)\ttrain1\tyes\tno" + ($0 == "x64" ? "\tvmx" : "")))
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
    for key in limitRequirements.map(\.key) {
      try makeLimitCapture(root: root, ref: ref, key: key, collection: id)
    }
    for key in fuzzRequirements.map(\.key) {
      try makeFuzzCapture(root: root, ref: ref, key: key, collection: id)
    }
    try makeObjectCoverageCapture(root: root, ref: ref, collection: id)
    for key in ["syscall.valid-index", "syscall.invalid-index"] {
      try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id)
    }
    try makeLoaderRelocationCoverageCapture(root: root, ref: ref, collection: id)
    for key in allocatorBehaviorNames.keys {
      try writeAllocatorCapture(root: root, ref: ref, key: key, collection: id)
    }
    for key in loaderBehaviorNames.keys {
      try writeLoaderCapture(root: root, ref: ref, key: key, collection: id)
    }
    try writeBootCapture(root: root, ref: ref, collection: id)
    for key in memoryBehaviorNames.keys {
      try writeMemoryCapture(root: root, ref: ref, key: key, collection: id)
    }
    let requiredKeys = Set(samples(ref).map(\.key))
    for key in storageBehaviorNames.keys where requiredKeys.contains(key) {
      try writeStorageCapture(root: root, ref: ref, key: key, collection: id)
    }
    for key in securityBehaviorNames.keys {
      try writeSecurityCapture(root: root, ref: ref, key: key, collection: id)
    }
    let behaviorSuites: [([String: String], String, String)] = [
      (objectIPCBehaviorNames, "object-ipc-behavior", "tarwin-object-ipc-health"),
      (schedulingBehaviorNames, "scheduling-behavior", "tarwin-scheduling-health"),
      (securityBehaviorNames, "security-behavior", "tarwin-security-health"),
      (platformBehaviorNames, "platform-behavior", "tarwin-platform-health"),
      (trainBehaviorNames, "train-behavior", "tarwin-train-health"),
      (traceBehaviorNames, "trace-behavior", "tarwin-trace-health"),
      (deviceBehaviorNames, "device-behavior", "tarwin-device-health"),
      (gpuBehaviorNames, "gpu-behavior", "tarwin-gpu-health"),
      (networkBehaviorNames, "network-behavior", "tarwin-network-health"),
      (hypervisorBehaviorNames, "hypervisor-behavior", "tarwin-hypervisor-health"),
      (powerBehaviorNames, "power-behavior", "tarwin-power-health"),
      (probeBehaviorNames, "probe-behavior", "tarwin-probe-health"),
      (tvmmBehaviorNames, "tvmm-behavior", "tarwin-tvmm-health"),
      (androidBehaviorNames, "android-behavior", "tarwin-android-health"),
    ]
    for (names, rowKind, health) in behaviorSuites {
      for (key, behavior) in names {
        try writeBehaviorHealthCapture(
          root: root, ref: ref, key: key, collection: id,
          rowKind: rowKind, health: health, behavior: behavior)
      }
    }
    for key in timeBehaviorNames.keys {
      try writeTimeCapture(root: root, ref: ref, key: key, collection: id)
    }
    for key in bootUpdateBehaviorNames.keys {
      try writeBootUpdateCapture(root: root, ref: ref, key: key, collection: id)
    }
    for diagnostic in diagnosticDefinitions {
      try makeDiagnosticCoverageCapture(
        root: root, ref: ref, key: diagnostic.key, collection: id)
    }
    try makePowerCapture(root: root, ref: ref, collection: id)
    try makeTraceBoundCapture(root: root, ref: ref, collection: id)
    #expect(collect(try acceptanceTool("true"), root.path, ref, id))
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
  let ref = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt-x64\ttrain1\tyes\tno\tvmx"))
  let inventory = base.appendingPathComponent("inventory")
  try Data((ref.row + "\n").utf8).write(to: inventory)
  _ = try #require(archiveID(root.path, [ref], create: true))
  #expect(run(["--qemu-suites", inventory.path, root.path]) == 1)
}
