import Foundation

let qemuMilestones = [
  "w0.tarboot-kernel-self-test", "w1.smp-signed-init", "w1.objects", "w1.ipc",
]
let roleKey = "platform.form-factor"

// Full section 34 functional cases for an emulator rehearsal. Nested and
// confidential virtualization are optional hardware features (§23.6): a
// declared emulator machine runs the execution form when present and the
// refusal form when absent. Only an inventory-less backlog carries both
// unknown branches.
func qemuSuiteCases(
  _ arch: String, backend: String? = nil, nested: Bool? = nil, confidential: Bool? = nil
) -> [String] {
  var required = cases() + platformCases(arch, backend: backend)
  if let nested {
    required.append(nested ? "hv.nested" : "hv.reject-nested")
  } else {
    required += ["hv.nested", "hv.reject-nested"]
  }
  if let confidential {
    required.append(confidential ? "hv.confidential-attestation" : "hv.reject-confidential")
  } else {
    required += ["hv.confidential-attestation", "hv.reject-confidential"]
  }
  return required
}

func requiredCases(_ ref: Reference) -> [String] {
  switch ref.target {
  case .physical: deviceCases(ref)
  case .qemu: qemuMilestones
  case .qemuSuite:
    qemuSuiteCases(
      ref.arch, backend: ref.backend, nested: ref.nested, confidential: ref.confidential)
  }
}

func deviceCases(_ ref: Reference) -> [String] {
  var required =
    cases() + platformCases(ref.arch, backend: ref.backend) + nativeStorageCases(ref.storage)
  required.append(ref.nested ? "hv.nested" : "hv.reject-nested")
  required.append(ref.confidential ? "hv.confidential-attestation" : "hv.reject-confidential")
  return required
}

struct Sample {
  let key, system: String
  let trial: Int
  var stem: String { "\(key)/\(system)-\(trial)" }
  var row: String { "\(key)\t\(system)\t\(trial)\n" }
}

// A controller may batch reboots, but may not reuse another trial's samples.
func samples(_ ref: Reference) -> [Sample] {
  if ref.target != .physical {
    return requiredCases(ref).map { Sample(key: $0, system: "tarwin", trial: 1) }
  }
  var plan = requiredCases(ref).map { Sample(key: $0, system: "tarwin", trial: 1) }
  plan.append(Sample(key: roleKey, system: "tarwin", trial: 1))
  for b in budgets(ref.battery) {
    let comparators =
      b.baseline == "best-fs"
      ? ["linux-ext4", "linux-btrfs"]
      : b.baseline == "absolute" ? [] : [b.baseline]
    for system in ["tarwin"] + comparators {
      plan += (1...10).map { Sample(key: b.name, system: system, trial: $0) }
    }
  }
  return plan
}

// The adapter receives machine-readable test definitions next to its plan.
// They are data input, not evidence: collection seals their exact bytes so a
// definition cannot be weakened before, during or after the run.
func requiredDefinitions(_ ref: Reference, run: UUID) -> String {
  var lines = ["tarwin-conformance-definitions\tv8\t26.11.1\t" + run.uuidString]
  let keys = ref.target == .physical ? requiredCases(ref) + [roleKey] : requiredCases(ref)
  for key in keys { lines.append("case\t" + key) }
  if ref.target == .qemuSuite {
    lines.append(
      "qemu-execution-artifact\tqemu/execution.tsv\ttarwin-qemu-execution\tv1\tinventory-bound\tcanonical-order\tmachine-width-started-exact\tinput-output-digests\tclean-qemu-exit")
    lines.append(
      "qemu-execution-file\tqemu/machine.tsv\tmachine-description-copy\tsha256-cross-bound")
    lines.append(
      "qemu-execution-file\tqemu/serial.log\traw-transcript\tsha256-cross-bound")
    lines.append(
      "qemu-execution-file\tqemu/process.log\temulator-output\tsha256-cross-bound\tmay-be-empty")
  }
  let required = Set(keys)
  if required.contains("objects.types-rights-signals") {
    lines.append(
      "coverage\tobjects.types-rights-signals\ttarwin-object-coverage\tv1\tobject-type:defined-pass|reserved-rejected,object-right:enforced,object-signal:observed")
    for type in objectTypeDefinitions {
      lines.append(
        ["object-type", String(type.code), type.name, type.disposition].joined(separator: "\t"))
    }
    for right in objectRightDefinitions {
      lines.append(["object-right", String(right.bit), right.name, "enforce"].joined(separator: "\t"))
    }
    for signal in objectSignalDefinitions {
      lines.append(["object-signal", String(signal.bit), signal.name, "enforce"].joined(separator: "\t"))
    }
  }
  if required.contains("syscall.valid-index") || required.contains("syscall.invalid-index") {
    if required.contains("syscall.valid-index") {
      lines.append("coverage\tsyscall.valid-index\ttarwin-syscall-coverage\tv1\tcall:valid-executed")
    }
    if required.contains("syscall.invalid-index") {
      lines.append("coverage\tsyscall.invalid-index\ttarwin-syscall-coverage\tv1\tcall:invalid-rejected")
    }
    for call in syscallCallDefinitions {
      lines.append(
        ["syscall", String(call.number), call.symbol, "valid-and-invalid-arguments"]
          .joined(separator: "\t"))
    }
  }
  if required.contains("loader.relocations") {
    lines.append(
      "coverage\tloader.relocations\ttarwin-loader-relocation-coverage\tv1\tloader-relocation:executed")
    for relocation in loaderRelocationDefinitions {
      lines.append(relocation.row(arch: ref.arch))
    }
  }
  for diagnostic in diagnosticDefinitions where required.contains(diagnostic.key) {
    lines.append(
      "coverage\t\(diagnostic.key)\ttarwin-diagnostic-health\tv1\tdiagnostic:required-response")
    lines.append(diagnostic.row)
  }
  appendBehaviorDefinition(lines: &lines, required: required, key: "boot.ab-fallback")
  appendBehaviorDefinitions(lines: &lines, required: required, names: allocatorBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: memoryBehaviorNames)
  for key in required.filter({ $0.hasPrefix("storage.") }).sorted() {
    appendBehaviorDefinition(lines: &lines, required: required, key: key)
  }
  appendBehaviorDefinitions(lines: &lines, required: required, names: securityBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: platformBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: trainBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: traceBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: objectIPCBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: schedulingBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: deviceBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: gpuBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: networkBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: hypervisorBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: powerBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: probeBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: tvmmBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: androidBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: loaderBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: timeBehaviorNames)
  appendBehaviorDefinitions(lines: &lines, required: required, names: bootUpdateBehaviorNames)
  for limit in limitRequirements where required.contains(limit.key) {
    lines.append("limit\t" + limit.row)
    lines.append(limitEvidenceRow(limit))
  }
  for fuzz in fuzzRequirements where required.contains(fuzz.key) {
    lines.append(fuzz.row)
  }
  for bound in traceBoundRequirements where required.contains(bound.key) {
    lines.append(bound.row)
  }
  if ref.target == .physical {
    lines.append(
      [
        "reference-isa", ref.arch, referenceISATarget(ref.arch), "reference-isa-features", "v2",
        "logical-cpus-required",
      ].joined(separator: "\t"))
    lines.append(
      "reference-isa-cpus\tlogical-cpus\tdecimal-positive\tmaximum\t"
        + String(referenceMaximumLogicalCPUs))
    lines.append(
      [
        "reference-evidence", "tarwin-reference-evidence", "v1",
        referenceEvidenceArtifacts.map { $0.role }.joined(separator: ","),
      ].joined(separator: "\t"))
    for artifact in referenceEvidenceArtifacts {
      lines.append(
        [
          "reference-artifact", artifact.role, artifact.file, "regular-nonempty",
          String(referenceEvidenceArtifactMaximumBytes),
        ]
          .joined(separator: "\t"))
    }
    lines.append(
      [
        "reference-platform-format", "tarwin-platform-capabilities", "v1",
        "collection-arch-serial-bound", "canonical-row-order",
        "firmware-kind,firmware-version,firmware-verification,table-kind,table-version,iommu-kind,iommu-coverage,root-of-trust,root-of-trust-counters,root-of-trust-sealed-storage,memory-bytes,storage-kind,storage-version,storage-bytes,random-source",
      ].joined(separator: "\t"))
    lines.append(
      "reference-platform-requirement\tfirmware\tuefi-2.9-secure-boot-acpi-6.4|soc-verified-boot-devicetree-0.4")
    lines.append(
      "reference-platform-requirement\tmachine\tiommu-architecture-bound-all-dma-capable\troot-monotonic-sealed\tmemory-role-floor\tstorage-nvme-1.4-or-ufs-4.0-256gb\trandom-hardware-source")
    lines.append(
      "reference-platform-requirement\tentropy\tisa-bound-direct-source-or-platform-device")
    lines.append(
      [
        "form-factor-format", "tarwin-form-factor-health", "v1",
        "collection-key-arch-serial-build-machine-identity-bound", "canonical-row-order",
        "result-role-consistent",
        "observation-complete", "nonempty-raw-evidence",
      ].joined(separator: "\t"))
    for role in platformFormFactorRoles {
      lines.append(["form-factor-role", role, "allowed"].joined(separator: "\t"))
    }
    lines.append(
      [
        "performance-method-artifact", "workload-versions", "workload-versions.tsv",
        "tarwin-workload-versions", "v1", "collection-arch-serial-bound",
        "canonical-budget-population", "budget-key-workload-version",
      ].joined(separator: "\t"))
    lines.append(
      [
        "performance-method-artifact", "workload-configuration", "workload-configuration.tsv",
        "tarwin-workload-configuration", "v1", "collection-arch-serial-bound",
        "canonical-budget-population", "budget-key-configuration-sha256-payload-configuration-utf8-hex",
      ].joined(separator: "\t"))
    lines.append(
      [
        "performance-method-artifact", "compiler-options", "compiler-options.txt",
        "tarwin-compiler-options", "v1", "collection-arch-serial-bound",
        "canonical-budget-population", "budget-key-compiler-options-sha256-payload-options-utf8-hex",
      ].joined(separator: "\t"))
    lines.append(
      [
        "linux-comparator-format", "tarwin-linux-comparator-evidence", "v1",
        "collection-arch-serial-linux-build-bound", "canonical-row-order",
        "kernel-series-mainline-stable", "kernel-version-decimal-mainline",
        "kernel-configuration-sha256-payload-configuration-utf8-hex",
        "compiler-options-sha256-payload-options-utf8-hex",
      ].joined(separator: "\t"))
    lines.append(
      "linux-comparator-requirement\tlatest-stable-mainline\tsame-hardware\tconfigured-per-workload\treviewable-release-configuration-toolchain")
    if let backend = ref.backend {
      lines.append(["reference-isa-backend", backend].joined(separator: "\t"))
    }
    for feature in referenceISAFeatures(arch: ref.arch, backend: ref.backend) {
      lines.append(
        ["reference-isa-feature", feature, "present", "all-cores"].joined(separator: "\t"))
    }
    for budget in budgets(ref.battery) {
      lines.append(
        [
          "budget", budget.name, budget.baseline, budget.limitText,
          budget.lower ? "lower-is-better" : "higher-is-better", budget.unit, "10",
        ].joined(separator: "\t"))
      lines.append(performanceEvidenceRow(budget))
    }
  }
  return lines.joined(separator: "\n") + "\n"
}

private func definitionsURL(_ root: String, _ ref: Reference) -> URL {
  URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial + ".definitions.tsv")
}

func readExactDefinitions(_ root: String, _ ref: Reference, run: UUID) -> Data? {
  let url = definitionsURL(root, ref)
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .linkCountKey]),
    info.isRegularFile == true, info.linkCount == 1,
    let size = info.fileSize, size <= 1 << 20,
    let data = try? Data(contentsOf: url), data == Data(requiredDefinitions(ref, run: run).utf8)
  else { return nil }
  return data
}

// Archive evaluation requires proof that the controller observed a clean
// adapter exit for this inventory, exact definitions and plan, not just a
// directory of samples.
private func receiptURL(_ root: String, _ ref: Reference) -> URL {
  URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial + ".complete.tsv")
}

private func receipt(_ root: String, _ ref: Reference, _ run: UUID) -> Data? {
  let plan = samples(ref)
  guard let definitions = readExactDefinitions(root, ref, run: run),
    let hashes = captureHashes(root, ref, plan, collection: run)
  else { return nil }
  var data = Data(("v6\t26.11.1\t" + run.uuidString + "\n" + ref.row + "\n").utf8)
  data.append(definitions)
  data.append(hashes)
  return data
}

func completedCollection(_ root: String, _ ref: Reference, _ run: UUID) -> Bool {
  let url = receiptURL(root, ref)
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .linkCountKey]),
    info.isRegularFile == true, info.linkCount == 1,
    let size = info.fileSize, size <= 1 << 20,
    let expected = receipt(root, ref, run), size == expected.count
  else { return false }
  return (try? Data(contentsOf: url)) == expected
}

func collect(_ program: String, _ root: String, _ ref: Reference, _ run: UUID) -> Bool {
  let rootURL = URL(fileURLWithPath: root)
  let plan = rootURL.appendingPathComponent(ref.serial + ".plan.tsv")
  let adapterLog = rootURL.appendingPathComponent(ref.serial + ".adapter.log")
  do {
    try requiredDefinitions(ref, run: run).write(
      to: definitionsURL(root, ref), atomically: true, encoding: .utf8)
    try samples(ref).map(\.row).joined().write(to: plan, atomically: true, encoding: .utf8)
    // Adapter diagnostics are audit output, not the controller's machine-readable
    // report. Capture both streams in the evidence directory rather than letting
    // a lab tool interleave prose with PASS/FAIL rows on this process's stdout.
    if FileManager.default.fileExists(atPath: adapterLog.path) {
      try FileManager.default.removeItem(at: adapterLog)
    }
    guard FileManager.default.createFile(atPath: adapterLog.path, contents: nil),
      let output = try? FileHandle(forWritingTo: adapterLog)
    else { return false }
    defer { try? output.close() }

    let child = Process()
    child.executableURL = URL(fileURLWithPath: program)
    child.arguments = [ref.arch, ref.serial, ref.tarwin, ref.linux, root, plan.path]
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = output
    child.standardError = output
    try child.run()
    child.waitUntilExit()
    guard child.terminationReason == .exit && child.terminationStatus == 0,
      validReferenceEvidence(root: root, ref: ref, collection: run),
      let sealed = receipt(root, ref, run)
    else { return false }
    try sealed.write(to: receiptURL(root, ref), options: .atomic)
    return true
  } catch { return false }
}
