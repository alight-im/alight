import Foundation

struct LimitHealth: Equatable {
  let cleanupComplete: Bool
  let partialSuccessNone: Bool
  let overrideExercised: Bool
  let machineProcessors: UInt64
  let concurrentActors: UInt64
  let concurrentUseExercised: Bool
  let concurrentOvercommitNone: Bool
  let concurrentCleanupComplete: Bool
  let maximumBoundaryAccepted: UInt64?
  let maximumBeyondRejected: UInt64?
  let rangeLowerAccepted: UInt64?
  let rangeUpperAccepted: UInt64?
  let rangeBelowRejected: UInt64?
  let rangeAboveRejected: UInt64?
  let rangeNonPowerRejected: UInt64?

  /// Whether the capture is an internally consistent execution of the
  /// required measurement method. Unlike `healthy`, this deliberately does
  /// not compare the observed boundary with the specification: a wrong
  /// boundary is durable FAIL evidence, not malformed methodology. Method
  /// consistency does require the beyond rows to be the one-beyond probes of
  /// the measured boundary, because otherwise the capture did not execute the
  /// sealed experiment it claims to describe.
  func methodConsistent(_ requirement: LimitRequirement) -> Bool {
    guard cleanupComplete, partialSuccessNone, concurrentUseExercised,
      concurrentOvercommitNone, concurrentCleanupComplete,
      machineProcessors >= 2, machineProcessors <= referenceMaximumLogicalCPUs,
      concurrentActors == machineProcessors
    else { return false }
    let needsOverride =
      requirement.key == "limits.threads-policy" || requirement.key == "limits.handles-policy"
      || requirement.key == "limits.queue-option"
    guard overrideExercised == needsOverride else { return false }
    if requirement.rule == "maximum" {
      guard let accepted = maximumBoundaryAccepted, let rejected = maximumBeyondRejected,
        accepted < UInt64.max
      else { return false }
      return rejected == accepted + 1
    }
    guard requirement.rule == "inclusive-power-of-two-range",
      let lower = rangeLowerAccepted, let upper = rangeUpperAccepted,
      let below = rangeBelowRejected, let above = rangeAboveRejected,
      let nonPower = rangeNonPowerRejected,
      lower > 0, lower <= upper, below < UInt64.max, below + 1 == lower,
      upper < UInt64.max,
      above == upper + 1, nonPower >= lower, nonPower <= upper,
      (nonPower & (nonPower - 1)) != 0
    else { return false }
    return true
  }

  func healthy(_ requirement: LimitRequirement) -> Bool {
    guard methodConsistent(requirement) else { return false }
    if requirement.rule == "maximum" {
      guard let boundary = UInt64(requirement.first) else { return false }
      return maximumBoundaryAccepted == boundary
    }
    guard requirement.rule == "inclusive-power-of-two-range",
      let lower = UInt64(requirement.first), let upper = UInt64(requirement.second)
    else { return false }
    return rangeLowerAccepted == lower && rangeUpperAccepted == upper
  }
}

private func limitDecimal(_ text: String) -> UInt64? {
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
  var value: UInt64 = 0
  for byte in text.utf8 {
    let digit = UInt64(byte - 48)
    let multiplied = value.multipliedReportingOverflow(by: 10)
    if multiplied.overflow { return nil }
    let added = multiplied.partialValue.addingReportingOverflow(digit)
    if added.overflow { return nil }
    value = added.partialValue
  }
  return value
}

// Parses the machine-readable prefix of one §32 limit capture. Field rows
// are positional in exactly the sequence sealed beside each decimal limit;
// reordering is malformed even when the same names are present. The expected
// numeric boundaries come from the controller's sealed definitions; the
// capture must state which actual count was accepted or rejected, whether a
// specified policy/option override was exercised, that rejection cleaned up
// without partial success, and that one simultaneous actor on every logical
// processor exercised the limit without overcommit or leaked cleanup. Raw
// target output may follow the terminator.
func limitHealth(root: String, ref: Reference, key: String, collection: UUID) -> LimitHealth? {
  guard limitRequirements.contains(where: { $0.key == key }) else { return nil }
  guard let text = strictCapturePrefixText(
    root: root, ref: ref, key: key, marker: "end\ttarwin-limit-health",
    maximumBytes: 64 * 1024, requiresRawSuffix: true)
  else { return nil }
  return limitHealth(text: text, ref: ref, key: key, collection: collection)
}

/// Parses exactly one canonical health prefix already separated from any raw
/// target bytes. This text-level operation is shared by the archival parser
/// and adapter-facing canonical serializer, so neither side can drift into a
/// parallel interpretation of strict limit evidence.
func limitHealth(text: String, ref: Reference, key: String, collection: UUID) -> LimitHealth? {
  guard let requirement = limitRequirements.first(where: { $0.key == key }) else { return nil }
  var lines = text.components(separatedBy: .newlines).makeIterator()
  guard lines.next() == "tarwin-limit-health\tv3\t26.11.1" else { return nil }

  var singles: [String: String] = [:]
  var terminated = false
  var position = 0
  let identity = ["collection", "key", "arch", "build", "rule", "unit"]
  let numeric: [String]
  if requirement.rule == "maximum" {
    numeric = ["boundary-accepted", "beyond-rejected"]
  } else {
    numeric = [
      "lower-boundary-accepted", "upper-boundary-accepted", "below-range-rejected",
      "above-range-rejected", "non-power-rejected",
    ]
  }
  let health = [
    "override", "cleanup", "partial-success", "machine-processors", "concurrent-actors",
    "concurrent-use", "concurrent-overcommit", "concurrent-cleanup",
  ]
  let names = identity + numeric + health
  while let line = lines.next() {
    if line == "end\ttarwin-limit-health" {
      terminated = true
      break
    }
    guard position < names.count, line.hasPrefix(names[position] + "\t") else { return nil }
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, singles[fields[0]] == nil else { return nil }
    singles[fields[0]] = fields[1]
    position += 1
  }
  guard terminated, position == names.count else { return nil }

  guard Set(singles.keys) == Set(names),
    singles["collection"] == collection.uuidString,
    singles["key"] == key,
    singles["arch"] == ref.arch,
    singles["build"] == ref.tarwin,
    singles["rule"] == requirement.rule,
    singles["unit"] == requirement.unit,
    let override = singles["override"], override == "exercised" || override == "not-applicable",
    let cleanup = singles["cleanup"], cleanup == "complete" || cleanup == "incomplete",
    let partial = singles["partial-success"], partial == "none" || partial == "present",
    let concurrentUse = singles["concurrent-use"],
    concurrentUse == "exercised" || concurrentUse == "not-exercised",
    let concurrentOvercommit = singles["concurrent-overcommit"],
    concurrentOvercommit == "none" || concurrentOvercommit == "present",
    let concurrentCleanup = singles["concurrent-cleanup"],
    concurrentCleanup == "complete" || concurrentCleanup == "incomplete"
  else { return nil }
  guard let machineProcessors = singles["machine-processors"].flatMap(limitDecimal),
    let concurrentActors = singles["concurrent-actors"].flatMap(limitDecimal)
  else { return nil }

  func number(_ name: String) -> UInt64?? {
    guard let text = singles[name] else { return nil }
    return Optional(limitDecimal(text))
  }
  var values: [String: UInt64] = [:]
  for name in numeric {
    guard let parsed = number(name), let value = parsed else { return nil }
    values[name] = value
  }
  return LimitHealth(
    cleanupComplete: cleanup == "complete",
    partialSuccessNone: partial == "none",
    overrideExercised: override == "exercised",
    machineProcessors: machineProcessors,
    concurrentActors: concurrentActors,
    concurrentUseExercised: concurrentUse == "exercised",
    concurrentOvercommitNone: concurrentOvercommit == "none",
    concurrentCleanupComplete: concurrentCleanup == "complete",
    maximumBoundaryAccepted: values["boundary-accepted"],
    maximumBeyondRejected: values["beyond-rejected"],
    rangeLowerAccepted: values["lower-boundary-accepted"],
    rangeUpperAccepted: values["upper-boundary-accepted"],
    rangeBelowRejected: values["below-range-rejected"],
    rangeAboveRejected: values["above-range-rejected"],
    rangeNonPowerRejected: values["non-power-rejected"])
}

func limitVerdict(
  root: String, ref: Reference, key: String, collection: UUID,
  qemuMachineProcessors: UInt64? = nil
) -> Verdict {
  guard let value = evidence(root, ref, key, "tarwin", 1) else { return .missing }
  if value == "fail" { return .missed }
  guard value == "pass" else { return .missing }
  guard let requirement = limitRequirements.first(where: { $0.key == key }),
    let health = limitHealth(root: root, ref: ref, key: key, collection: collection)
  else { return .missing }
  guard health.healthy(requirement) else { return .missed }
  if ref.target == .physical {
    // AC-027's “every processor of the machine” is the machine population
    // sealed in the reference-ISA artifact, not a second number the limit
    // capture may choose independently. A contradiction means the capture did
    // not measure the machine population its own archive describes.
    guard let machineProcessors = referenceLogicalCPUs(root: root, ref: ref, collection: collection)
    else { return .missing }
    guard health.machineProcessors == machineProcessors else { return .missed }
  }
  if ref.target == .qemuSuite {
    // In the conformance-owned emulator the machine population is likewise
    // external to a case capture: it is the QEMU SMP width sealed in the
    // execution artifact. Cross-binding it here prevents a case from claiming
    // all-machine concurrency on a different machine shape.
    if let qemuMachineProcessors {
      guard health.machineProcessors == qemuMachineProcessors else { return .missed }
    } else {
      guard let execution = qemuExecutionEvidence(root: root, ref: ref, collection: collection)
      else { return .missing }
      guard health.machineProcessors == execution.machineProcessors else { return .missed }
    }
  }
  return .passed
}
