import Foundation
import Testing

import ProcessControl
import QemuExecutionEvidence

@testable import Acceptance

func acceptanceTool(_ name: String) throws -> String {
  try #require(
    executableInSearchPath(name, path: ProcessInfo.processInfo.environment["PATH"] ?? ""))
}

/// Writes one archive sample in the strict behavior-health wire shape shared
/// by the finite §34.1 functional suites. Tests still choose outcome/result
/// explicitly; this helper only removes duplicated TSV framing.
func writeBehaviorHealthCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  rowKind: String, health: String, behavior: String,
  outcome: String = "completed-passed", result: String = "pass", extraRow: String? = nil
) throws {
  var lines = [
    health + "\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    rowKind + "\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\t" + health)
  lines.append("raw target observations follow")
  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let tsv = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1", result,
  ].joined(separator: "\t")
  try Data(tsv.utf8).write(to: stem.appendingPathExtension("tsv"))
}

func referenceTestHex(_ text: String) -> String {
  Data(text.utf8).map { String(format: "%02x", $0) }.joined()
}

func referenceTestDigest(_ text: String) -> String {
  Data(text.utf8).withUnsafeBytes { performanceSHA256Hex($0) }
}

/// Writes the canonical physical-reference binding record and nonempty audit
/// artifacts for tests whose collection path must pass the harness boundary.
/// The method artifacts use the same default workload identity, version,
/// configuration digest and compiler evidence as `writePerformanceCapture`,
/// so a fixture can vary one capture at a time and observe the exact verdict
/// for that variation.
func writeReferenceEvidence(root: URL, ref: Reference, collection: UUID) throws {
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  var lines = [
    "tarwin-reference-evidence\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "arch\t" + ref.arch,
    "isa-target\t" + referenceISATarget(ref.arch),
    "serial\t" + ref.serial,
    "tarwin-build\t" + ref.tarwin,
    "linux-build\t" + ref.linux,
  ]
  lines += referenceEvidenceArtifacts.map { "artifact\t" + $0.role }
  lines.append("end\ttarwin-reference-evidence")
  try Data((lines.joined(separator: "\n") + "\n").utf8).write(
    to: directory.appendingPathComponent("evidence.tsv"))
  try Data((collection.uuidString + "\n" + ref.row + "\n").utf8).write(
    to: root.appendingPathComponent("collection.tsv"))

  func methodArtifact(_ name: String, rows: [String]) -> String {
    ([
      name + "\tv1\t26.11.1",
      "collection\t" + collection.uuidString,
      "arch\t" + ref.arch,
      "serial\t" + ref.serial,
    ] + rows + ["end\t" + name]).joined(separator: "\n") + "\n"
  }
  let allBudgets = budgets(ref.battery)
  let workloadVersions = methodArtifact(
    "tarwin-workload-versions",
    rows: allBudgets.map { budget in
      [
        "budget", budget.name, performanceRequiredWorkload(budget.name) ?? "reference-workload",
        "1.0",
      ].joined(separator: "\t")
    })
  let workloadConfiguration = methodArtifact(
    "tarwin-workload-configuration",
    rows: allBudgets.map { budget in
      let payload = "reference configuration for " + budget.name
      return [
        "budget", budget.name, referenceTestDigest(payload), referenceTestHex(payload),
        "configuration-utf8-hex",
      ].joined(separator: "\t")
    })
  let compilerOptions = methodArtifact(
    "tarwin-compiler-options",
    rows: allBudgets.map { budget in
      if performanceCompilerBound(budget.name) {
        let payload = "reference compiler options for " + budget.name
        return [
          "budget", budget.name, "reference-compiler", referenceTestDigest(payload),
          referenceTestHex(payload), "options-utf8-hex",
        ].joined(separator: "\t")
      }
      return ["budget", budget.name, "-", "-", "-", "options-utf8-hex"].joined(separator: "\t")
    })

  for artifact in referenceEvidenceArtifacts {
    let contents: String
    switch artifact.role {
    case "reference-isa-features":
      contents = requiredReferenceISAFeatureEvidence(ref: ref, collection: collection, logicalCPUs: 8)
    case "platform-capabilities":
      contents = requiredPlatformCapabilityEvidence(ref: ref, collection: collection)
    case "workload-versions": contents = workloadVersions
    case "workload-configuration": contents = workloadConfiguration
    case "compiler-options": contents = compilerOptions
    case "linux-comparator-build":
      contents = requiredLinuxComparatorEvidence(ref: ref, collection: collection)
    default: contents = artifact.role + " fixture\n"
    }
    try Data(contents.utf8).write(to: directory.appendingPathComponent(artifact.file))
  }
}

/// Valid raw target figures for one trivial-probe trial whose best-round
/// difference is `overhead * 4096 + differenceAdjustment` nanoseconds.
/// Repetitions after the first are deliberately a little slower so the best
/// rows are a nontrivial function of the seven raw round totals rather than
/// copies of one repeated observation.
func probeTrivialRawEvidenceLines(overhead: UInt64, differenceAdjustment: UInt64 = 0) -> [String] {
  let rounds = probeTrivialOverheadRounds
  let unarmedBest = rounds * 1000
  let difference = overhead * rounds + differenceAdjustment
  let armedBest = unarmedBest + difference
  var lines = [
    "rounds \(rounds)",
    "repetitions \(probeTrivialOverheadMinimumSamples)",
    "verified-worst-case-instructions 12",
    "unarmed-total-nanoseconds \(unarmedBest)",
    "unarmed-hit-nanoseconds \(unarmedBest / rounds)",
    "armed-total-nanoseconds \(armedBest)",
    "armed-hit-nanoseconds \(armedBest / rounds)",
    "hit-overhead-nanoseconds \(difference / rounds)",
  ]
  var clock: UInt64 = 1_000_000
  for repetition in 1...probeTrivialOverheadMinimumSamples {
    let disturbance = (repetition - 1) * rounds
    let unarmedTotal = unarmedBest + disturbance
    let armedTotal = armedBest + disturbance
    let unarmedStart = clock
    let unarmedEnd = unarmedStart + unarmedTotal
    let armedStart = unarmedEnd + 97
    let armedEnd = armedStart + armedTotal
    clock = armedEnd + 97
    lines.append("unarmed-repetition-\(repetition)-start-nanoseconds \(unarmedStart)")
    lines.append("unarmed-repetition-\(repetition)-end-nanoseconds \(unarmedEnd)")
    lines.append("unarmed-repetition-\(repetition)-total-nanoseconds \(unarmedTotal)")
    lines.append("armed-repetition-\(repetition)-start-nanoseconds \(armedStart)")
    lines.append("armed-repetition-\(repetition)-end-nanoseconds \(armedEnd)")
    lines.append("armed-repetition-\(repetition)-total-nanoseconds \(armedTotal)")
  }
  return lines
}

/// Writes one strictly bound performance measurement. Tests can override one
/// health field at a time while keeping the rest of the series well formed.
func writePerformanceCapture(
  root: URL, ref: Reference, budget: Budget, system: String, trial: Int,
  value: some LosslessStringConvertible, collection: UUID, workload: String? = nil,
  version: String = "1.0", configuration: String? = nil,
  compiler: String? = nil, statistic: String? = nil, independent: String = "yes",
  interference: String = "isolated", raw: String = "complete", samples: UInt64 = 128,
  execution: String? = nil, machineProcessors: UInt64 = 8,
  measurementCores: UInt64? = nil, networkFlows: UInt64? = nil,
  networkLinkBitsPerSecond: UInt64? = nil, networkFields: Bool = true,
  probeDifferenceAdjustment: UInt64 = 0
) throws {
  let compilerBound = performanceCompilerBound(budget.name)
  let compilerName = compiler ?? (compilerBound ? "reference-compiler" : "-")
  let compilerOptions =
    compilerName == "-"
    ? "-"
    : referenceTestDigest("reference compiler options for " + budget.name)
  let configurationDigest =
    configuration ?? referenceTestDigest("reference configuration for " + budget.name)
  let lineRate = budget.name == performanceOneFlowLineRateKey
  let defaultCores =
    budget.name == "probe.trivial-ns"
    ? probeTrivialOverheadMeasurementCores
    : (lineRate ? min(machineProcessors, 4) : machineProcessors)
  let measuredCores = measurementCores ?? defaultCores
  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(budget.name)
    .appendingPathComponent("\(system)-\(trial)")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  var lines = [
    "tarwin-performance-health\tv4\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + budget.name,
    "arch\t" + ref.arch,
    "serial\t" + ref.serial,
    "machine-processors\t" + String(machineProcessors),
    "measurement-cores\t" + String(measuredCores),
  ]
  if lineRate && networkFields {
    lines += [
      "network-flows\t" + String(networkFlows ?? 1),
      "network-link-bits-per-second\t"
        + String(networkLinkBitsPerSecond ?? performance100GbELineRateBitsPerSecond),
    ]
  }
  lines += [
    "system\t" + system,
    "build\t" + evidenceBuild(ref, system: system),
    "trial\t" + String(trial),
    "execution\t" + (execution ?? "execution-" + system + "-" + String(trial)),
    "workload\t" + (workload ?? performanceRequiredWorkload(budget.name) ?? "reference-workload"),
    "workload-version\t" + version,
    "configuration\t" + configurationDigest,
    "compiler\t" + compilerName,
    "compiler-options\t" + compilerOptions,
    "statistic\t" + (statistic ?? performanceStatistic(budget.name)),
    "unit\t" + budget.unit,
    "samples\t" + String(samples),
    "independent\t" + independent,
    "interference\t" + interference,
    "raw-evidence\t" + raw,
    "end\ttarwin-performance-health",
  ]
  if budget.name == "probe.trivial-ns" {
    let valueText = String(describing: value)
    let wholeText = valueText.split(separator: ".", omittingEmptySubsequences: false).first.map(String.init)
    let overhead = wholeText.flatMap { UInt64($0) } ?? 1
    lines += probeTrivialRawEvidenceLines(
      overhead: overhead, differenceAdjustment: probeDifferenceAdjustment)
  } else {
    lines.append("raw workload observations follow")
  }
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let row = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, budget.name, system,
    evidenceBuild(ref, system: system), String(trial), String(value), budget.unit,
  ].joined(separator: "\t")
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
}

/// Writes the complete ten-trial system population required for one budget.
/// Tests use this as scale-shaped evidence: the controller and adapter
/// preflight both inspect every Tarwin and comparator trial rather than a
/// convenient one-row sample. Values stay strings because positional decimal
/// representation is itself part of the wire contract.
func writeFullPerformanceSeries(
  root: URL, ref: Reference, budget: Budget, collection: UUID,
  tarwinValue: String, comparatorValue: String = "1"
) throws {
  let systems =
    budget.baseline == "best-fs"
    ? ["linux-ext4", "linux-btrfs"]
    : budget.baseline == "absolute" ? [] : [budget.baseline]
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial,
      value: tarwinValue, collection: collection)
    for system in systems {
      try writePerformanceCapture(
        root: root, ref: ref, budget: budget, system: system, trial: trial,
        value: comparatorValue, collection: collection)
    }
  }
}

/// Writes a syntactically and digest-valid QEMU execution artifact for an
/// archive fixture. The fixture is synthetic, but it exercises the same
/// canonical-plan, definitions, transcript and process-log cross-binding the
/// scorer applies to adapter output.
func writeQemuExecutionEvidence(
  root: URL, ref: Reference, collection: UUID, machineProcessors: UInt64 = 2,
  processOutput: String = ""
) throws {
  let serialDirectory = root.appendingPathComponent(ref.serial)
  let directory = serialDirectory.appendingPathComponent("qemu")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  var machineLines = [
    "tarwin-qemu-machine\tv1",
    "nested\t" + (ref.nested ? "yes" : "no"),
    "confidential\t" + (ref.confidential ? "yes" : "no"),
  ]
  if let backend = ref.backend { machineLines.append("backend\t" + backend) }
  machineLines.append("end\ttarwin-qemu-machine")
  let machineData = Data((machineLines.joined(separator: "\n") + "\n").utf8)
  let processData = Data(processOutput.utf8)
  let canonicalPlan = samples(ref).map(\.row).joined()
  let canonicalDefinitions = requiredDefinitions(ref, run: collection)
  let planHash = QemuExecutionEvidenceFormat.sha256Hex(Data(canonicalPlan.utf8))
  let definitionsHash = QemuExecutionEvidenceFormat.sha256Hex(Data(canonicalDefinitions.utf8))

  var transcriptData = Data(
    (QemuExecutionEvidenceFormat.transcriptHeader + "\n"
      + "collection\t" + collection.uuidString + "\n"
      + "arch\t" + ref.arch + "\n"
      + "build\t" + ref.tarwin + "\n"
      + "plan-sha256\t" + planHash + "\n"
      + "definitions-sha256\t" + definitionsHash + "\n"
      + "machine-processors\t" + String(machineProcessors) + "\n"
      + "started-processors\t" + String(machineProcessors) + "\n"
      + "begin\ttarwin-qemu-suite\n").utf8)
  for sample in samples(ref) {
    let stem = serialDirectory.appendingPathComponent(sample.stem)
    try FileManager.default.createDirectory(
      at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: stem.appendingPathExtension("log").path) {
      try Data("fixture capture".utf8).write(to: stem.appendingPathExtension("log"))
    }
    if !FileManager.default.fileExists(atPath: stem.appendingPathExtension("tsv").path) {
      let row = [
        "26.11.1", ref.target.rawValue, ref.arch, ref.serial, sample.key, sample.system,
        ref.tarwin, String(sample.trial), "pass",
      ].joined(separator: "\t")
      try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
    }
    let capture = try Data(contentsOf: stem.appendingPathExtension("log"))
    let tsv = try String(contentsOf: stem.appendingPathExtension("tsv"), encoding: .utf8)
    var lines = tsv.components(separatedBy: "\n")
    if lines.count == 2 && lines[1].isEmpty { lines.removeLast() }
    let result = lines.count == 1 ? lines[0].components(separatedBy: "\t").last ?? "fail" : "fail"
    transcriptData.append(
      Data(("case-begin\t" + sample.key + "\t" + result + "\t" + String(capture.count) + "\n").utf8))
    transcriptData.append(capture)
    transcriptData.append(Data(("\ncase-end\t" + sample.key + "\n").utf8))
  }
  transcriptData.append(Data("end\ttarwin-qemu-suite\tcomplete\n".utf8))

  try machineData.write(to: directory.appendingPathComponent("machine.tsv"))
  try transcriptData.write(to: directory.appendingPathComponent("serial.log"))
  try processData.write(to: directory.appendingPathComponent("process.log"))
  let record = QemuExecutionEvidenceRecord(
    machineProcessors: machineProcessors, startedProcessors: machineProcessors,
    memoryMiB: 512, accelerator: ref.arch == "x64" ? "kvm" : "tcg",
    nested: ref.nested, confidential: ref.confidential, backend: ref.backend,
    imageSHA256: String(repeating: "0", count: 64),
    machineDescriptionSHA256: QemuExecutionEvidenceFormat.sha256Hex(machineData),
    planSHA256: planHash,
    definitionsSHA256: definitionsHash,
    transcriptSHA256: QemuExecutionEvidenceFormat.sha256Hex(transcriptData),
    processLogSHA256: QemuExecutionEvidenceFormat.sha256Hex(processData))
  let artifact = QemuExecutionEvidenceFormat.artifactText(
    collection: collection, arch: ref.arch, serial: ref.serial, build: ref.tarwin,
    record: record)
  try Data(artifact.utf8).write(to: directory.appendingPathComponent("execution.tsv"))
}

/// Rewrites the fixture transcript of one QEMU-suite archive through a
/// mutation and rebinds the execution artifact to the mutated digest. The
/// scorer's receipt recomputation therefore still matches: a nil verdict
/// after this mutation can only come from the deep length-framed transcript
/// validation itself, never from a trivially stale digest.
func mutateQemuTranscript(
  root: URL, ref: Reference, mutate: (inout Data) -> Void
) throws {
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("qemu")
  let serialURL = directory.appendingPathComponent("serial.log")
  let executionURL = directory.appendingPathComponent("execution.tsv")
  var transcript = try Data(contentsOf: serialURL)
  let originalDigest = QemuExecutionEvidenceFormat.sha256Hex(transcript)
  mutate(&transcript)
  try transcript.write(to: serialURL)
  let mutatedDigest = QemuExecutionEvidenceFormat.sha256Hex(transcript)
  var artifact = try String(contentsOf: executionURL, encoding: .utf8)
  guard artifact.contains(originalDigest) else {
    throw NSError(domain: "mutateQemuTranscript", code: 1)
  }
  artifact = artifact.replacingOccurrences(of: originalDigest, with: mutatedDigest)
  try Data(artifact.utf8).write(to: executionURL)
}
