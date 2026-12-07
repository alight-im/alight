import Foundation

/// The machine-readable strict health envelope used by one finite behavioral
/// conformance case. The acceptance catalog owns this shape: the controller's
/// parser, its sealed definitions and adapter-facing serializers all consume
/// the same row kind, health prefix and required behavior population rather
/// than maintaining parallel copies that can drift.
struct BehaviorEvidenceFormat: Equatable, Sendable {
  /// The three-column observation row, for example `memory-behavior`.
  let rowKind: String
  /// Health prefix base without its version or release fields, for example
  /// `tarwin-memory-health`.
  let health: String
  /// Every behavior row the case must account for, in canonical emission
  /// order. Most cases have exactly one row; multi-part cases such as A/B
  /// fallback keep their normative groups together in one capture.
  let behaviors: [String]

  var header: String { health + "\tv1\t26.11.1" }
  var terminator: String { "end\t" + health }
}

private func singleBehaviorEvidenceFormat(
  key: String, names: [String: String], rowKind: String, health: String
) -> BehaviorEvidenceFormat? {
  guard let behavior = names[key] else { return nil }
  return BehaviorEvidenceFormat(rowKind: rowKind, health: health, behaviors: [behavior])
}

// Every suite using the generic behavior-completion vocabulary. Suites with
// specialized row populations — object types/rights/signals, syscall tables,
// loader relocations, diagnostics, exact limits, continuous fuzzing and hard
// latency bounds — deliberately remain outside this format because their
// evidence rows carry different obligations.
func behaviorEvidenceFormat(key: String) -> BehaviorEvidenceFormat? {
  if key == "boot.ab-fallback" {
    return BehaviorEvidenceFormat(
      rowKind: "boot-ab-fallback", health: "tarwin-boot-ab-fallback-health",
      behaviors: bootABFallbackBehaviors)
  }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: allocatorBehaviorNames,
    rowKind: "allocator-behavior", health: "tarwin-allocator-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: memoryBehaviorNames,
    rowKind: "memory-behavior", health: "tarwin-memory-health")
  { return format }
  if let behavior = storageBehaviorName(key) {
    return BehaviorEvidenceFormat(
      rowKind: "storage-behavior", health: "tarwin-storage-health", behaviors: [behavior])
  }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: securityBehaviorNames,
    rowKind: "security-behavior", health: "tarwin-security-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: platformBehaviorNames,
    rowKind: "platform-behavior", health: "tarwin-platform-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: trainBehaviorNames,
    rowKind: "train-behavior", health: "tarwin-train-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: traceBehaviorNames,
    rowKind: "trace-behavior", health: "tarwin-trace-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: objectIPCBehaviorNames,
    rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: schedulingBehaviorNames,
    rowKind: "scheduling-behavior", health: "tarwin-scheduling-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: deviceBehaviorNames,
    rowKind: "device-behavior", health: "tarwin-device-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: gpuBehaviorNames,
    rowKind: "gpu-behavior", health: "tarwin-gpu-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: networkBehaviorNames,
    rowKind: "network-behavior", health: "tarwin-network-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: hypervisorBehaviorNames,
    rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: powerBehaviorNames,
    rowKind: "power-behavior", health: "tarwin-power-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: probeBehaviorNames,
    rowKind: "probe-behavior", health: "tarwin-probe-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: tvmmBehaviorNames,
    rowKind: "tvmm-behavior", health: "tarwin-tvmm-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: androidBehaviorNames,
    rowKind: "android-behavior", health: "tarwin-android-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: loaderBehaviorNames,
    rowKind: "loader-behavior", health: "tarwin-loader-health")
  { return format }
  if let format = singleBehaviorEvidenceFormat(
    key: key, names: timeBehaviorNames,
    rowKind: "time-behavior", health: "tarwin-time-health")
  { return format }
  return singleBehaviorEvidenceFormat(
    key: key, names: bootUpdateBehaviorNames,
    rowKind: "boot-update-behavior", health: "tarwin-boot-update-health")
}

/// Scores the behavior rows of an already separated strict health prefix.
/// `completed-passed` is the only healthy outcome. Completed wrong behavior
/// and failure before completion are durable FAIL evidence; an incomplete
/// behavior remains absent evidence because the case never finished the
/// observation sequence needed to judge the mechanism.
func behaviorCoverageHealth(
  lines: [String], key: String, ref: Reference, collection: UUID,
  format: BehaviorEvidenceFormat
) -> CoverageHealth? {
  guard lines.last == format.terminator || lines.dropLast().last == format.terminator,
    let rows = commonCoverageFields(
      lines, header: format.header, terminator: format.terminator, key: key, ref: ref,
      collection: collection)
  else { return nil }

  var outcomes: [String: String] = [:]
  for (_, fields) in rows {
    guard fields.count == 3, fields[0] == format.rowKind,
      format.behaviors.contains(fields[1]), outcomes[fields[1]] == nil
    else { return nil }
    outcomes[fields[1]] = fields[2]
  }
  guard outcomes.count == format.behaviors.count else { return nil }
  var healthy = true
  for behavior in format.behaviors {
    guard let outcome = outcomes[behavior], outcome != "incomplete" else { return nil }
    switch outcome {
    case "completed-passed": break
    case "completed-failed", "failed-incomplete": healthy = false
    default: return nil
    }
  }
  return CoverageHealth(healthy: healthy)
}

/// Reads and scores the strict behavior health capture for one catalog case.
/// The metadata lookup is part of the operation, so archive evaluation and
/// adapter-facing canonical generation cannot disagree about the health
/// prefix, row kind or required behavior population of that case.
func catalogBehaviorCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let format = behaviorEvidenceFormat(key: key),
    let lines = coveragePrefixLines(root: root, ref: ref, key: key, marker: format.terminator)
  else { return nil }
  return behaviorCoverageHealth(
    lines: lines, key: key, ref: ref, collection: collection, format: format)
}
