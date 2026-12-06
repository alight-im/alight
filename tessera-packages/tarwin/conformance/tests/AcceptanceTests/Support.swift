import Foundation
import Testing

import ProcessControl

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
    default: contents = artifact.role + " fixture\n"
    }
    try Data(contents.utf8).write(to: directory.appendingPathComponent(artifact.file))
  }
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
  networkLinkBitsPerSecond: UInt64? = nil, networkFields: Bool = true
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
  let measuredCores =
    measurementCores ?? (lineRate ? min(machineProcessors, 4) : machineProcessors)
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
    "raw workload observations follow",
  ]
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let row = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, budget.name, system,
    evidenceBuild(ref, system: system), String(trial), String(value), budget.unit,
  ].joined(separator: "\t")
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
}
