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
  var lines = ["tarwin-conformance-definitions\tv7\t26.11.1\t" + run.uuidString]
  let keys = ref.target == .physical ? requiredCases(ref) + [roleKey] : requiredCases(ref)
  for key in keys { lines.append("case\t" + key) }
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
  if required.contains("boot.ab-fallback") {
    lines.append(
      "coverage\tboot.ab-fallback\ttarwin-boot-ab-fallback-health\tv1\tboot-ab-fallback:completed-passed")
    for behavior in bootABFallbackBehaviors {
      lines.append(["boot-ab-fallback", behavior, "required"].joined(separator: "\t"))
    }
  }
  for (key, behavior) in allocatorBehaviorNames.sorted(by: { $0.key < $1.key }) where required.contains(key) {
    lines.append(
      "coverage\t\(key)\ttarwin-allocator-health\tv1\tallocator-behavior:completed-passed")
    lines.append(["allocator-behavior", behavior, "required"].joined(separator: "\t"))
  }
  for (key, behavior) in memoryBehaviorNames.sorted(by: { $0.key < $1.key }) where required.contains(key) {
    lines.append(
      "coverage\t\(key)\ttarwin-memory-health\tv1\tmemory-behavior:completed-passed")
    lines.append(["memory-behavior", behavior, "required"].joined(separator: "\t"))
  }
  for key in required.filter({ $0.hasPrefix("storage.") }).sorted() {
    guard let behavior = storageBehaviorName(key) else { continue }
    lines.append(
      "coverage\t\(key)\ttarwin-storage-health\tv1\tstorage-behavior:completed-passed")
    lines.append(["storage-behavior", behavior, "required"].joined(separator: "\t"))
  }
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: securityBehaviorNames,
    rowKind: "security-behavior", health: "tarwin-security-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: platformBehaviorNames,
    rowKind: "platform-behavior", health: "tarwin-platform-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: trainBehaviorNames,
    rowKind: "train-behavior", health: "tarwin-train-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: traceBehaviorNames,
    rowKind: "trace-behavior", health: "tarwin-trace-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: objectIPCBehaviorNames,
    rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: schedulingBehaviorNames,
    rowKind: "scheduling-behavior", health: "tarwin-scheduling-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: deviceBehaviorNames,
    rowKind: "device-behavior", health: "tarwin-device-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: gpuBehaviorNames,
    rowKind: "gpu-behavior", health: "tarwin-gpu-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: networkBehaviorNames,
    rowKind: "network-behavior", health: "tarwin-network-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: hypervisorBehaviorNames,
    rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: powerBehaviorNames,
    rowKind: "power-behavior", health: "tarwin-power-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: probeBehaviorNames,
    rowKind: "probe-behavior", health: "tarwin-probe-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: tvmmBehaviorNames,
    rowKind: "tvmm-behavior", health: "tarwin-tvmm-health")
  appendBehaviorDefinitions(
    lines: &lines, required: required, names: androidBehaviorNames,
    rowKind: "android-behavior", health: "tarwin-android-health")
  for (key, behavior) in loaderBehaviorNames.sorted(by: { $0.key < $1.key }) where required.contains(key) {
    lines.append(
      "coverage\t\(key)\ttarwin-loader-health\tv1\tloader-behavior:completed-passed")
    lines.append(["loader-behavior", behavior, "required"].joined(separator: "\t"))
  }
  for (key, behavior) in timeBehaviorNames.sorted(by: { $0.key < $1.key }) where required.contains(key) {
    lines.append(
      "coverage\t\(key)\ttarwin-time-health\tv1\ttime-behavior:completed-passed")
    lines.append(["time-behavior", behavior, "required"].joined(separator: "\t"))
  }
  for (key, behavior) in bootUpdateBehaviorNames.sorted(by: { $0.key < $1.key }) where required.contains(key) {
    lines.append(
      "coverage\t\(key)\ttarwin-boot-update-health\tv1\tboot-update-behavior:completed-passed")
    lines.append(["boot-update-behavior", behavior, "required"].joined(separator: "\t"))
  }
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

private func readExactDefinitions(_ root: String, _ ref: Reference, run: UUID) -> Data? {
  let url = definitionsURL(root, ref)
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
    info.isRegularFile == true, let size = info.fileSize, size <= 1 << 20,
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
    let hashes = captureHashes(root, ref, plan)
  else { return nil }
  var data = Data(("v6\t26.11.1\t" + run.uuidString + "\n" + ref.row + "\n").utf8)
  data.append(definitions)
  data.append(hashes)
  return data
}

func completedCollection(_ root: String, _ ref: Reference, _ run: UUID) -> Bool {
  let url = receiptURL(root, ref)
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
    info.isRegularFile == true, let size = info.fileSize, size <= 1 << 20,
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
