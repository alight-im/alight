import Foundation

struct Reference {
  enum Target: String { case physical, qemu, qemuSuite = "qemu-suite" }
  let target: Target
  let arch, serial, tarwin, linux: String
  let battery, nested, confidential: Bool
  let backend: String?
  let storage: [String]?  // nil: inventory unknown; empty: no transport enrolled
}

func safeID(_ id: String) -> Bool {
  !id.isEmpty && id.utf8.count <= 128 && id != "." && id != ".."
    && id.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        || [45, 46, 95].contains($0)
    }
}

private func validSiteID(_ id: String) -> Bool {
  safeID(id) && id.lowercased() != "collection.tsv"
    && ![".plan.tsv", ".complete.tsv", ".definitions.tsv"].contains(where: { id.lowercased().hasSuffix($0) })
}

func reference(_ line: String) -> Reference? {
  var f = line.components(separatedBy: "\t")
  var storage: [String]?
  if let field = f.last, field.hasPrefix("storage=") {
    let value = String(field.dropFirst("storage=".count))
    let names = value.components(separatedBy: ",")
    guard names.count <= 8, Set(names).count == names.count,
      names.allSatisfy({ id in
        (1...32).contains(id.utf8.count)
          && id.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
          }
      }), value == "none" || !names.contains("none")
    else { return nil }
    storage = value == "none" ? [] : names
    f.removeLast()
  }
  guard (8...9).contains(f.count), f[0] == "physical", ["aarch64", "x64", "rv64"].contains(f[1]),
    f.count == 8 || (f[1] == "x64" && ["vmx", "svm"].contains(f[8])),
    validSiteID(f[2]), f[3...4].allSatisfy(safeID),
    f[5...7].allSatisfy({ $0 == "yes" || $0 == "no" })
  else { return nil }
  return Reference(
    target: .physical, arch: f[1], serial: f[2], tarwin: f[3], linux: f[4], battery: f[5] == "yes",
    nested: f[6] == "yes", confidential: f[7] == "yes", backend: f.count == 9 ? f[8] : nil,
    storage: storage)
}

/// Whether a physical inventory row is complete enough for collection. Native
/// storage must be explicitly inventoried even when the explicit answer is
/// `storage=none`, and x64 must identify VMX or SVM because those mandatory
/// reference-ISA feature populations are architecturally distinct. Scoring and
/// adapter tooling share this one admission rule rather than maintaining
/// parallel interpretations of the inventory.
func admissiblePhysicalReference(_ ref: Reference) -> Bool {
  ref.storage != nil && (ref.arch != "x64" || ref.backend != nil)
}

// W0 is explicitly the Arm QEMU machine. Use the same target for the W1
// object and IPC suites, never the synthetic guest used in the HV probes.
func qemuReference(_ line: String) -> Reference? {
  let f = line.components(separatedBy: "\t")
  guard f.count == 4, f[0] == "qemu", f[1] == "aarch64",
    validSiteID(f[2]), safeID(f[3])
  else { return nil }
  return Reference(
    target: .qemu, arch: f[1], serial: f[2], tarwin: f[3], linux: "", battery: false,
    nested: false, confidential: false, backend: nil, storage: nil)
}

// The full-suite emulator rehearsal is independent of the aarch64-only W0/W1
// milestone archive. It has no battery or machine-role discovery, but nested
// and confidential virtualization are optional machine features exactly as on
// physical hardware. The operator-controlled emulator inventory therefore
// declares those two yes/no capabilities; an x64 row then names the CPU model's
// virtualization backend exactly as a physical row does. VMX and SVM are
// mutually exclusive CPU models, so an unidentified row could never complete
// both architectural suites.
func qemuSuiteReference(_ line: String) -> Reference? {
  let f = line.components(separatedBy: "\t")
  guard (6...7).contains(f.count), f[0] == "qemu-suite", ["aarch64", "x64", "rv64"].contains(f[1]),
    validSiteID(f[2]), safeID(f[3]),
    f[4...5].allSatisfy({ $0 == "yes" || $0 == "no" }),
    f.count == 6 ? f[1] != "x64" : f[1] == "x64" && ["vmx", "svm"].contains(f[6])
  else { return nil }
  return Reference(
    target: .qemuSuite, arch: f[1], serial: f[2], tarwin: f[3], linux: "", battery: false,
    nested: f[4] == "yes", confidential: f[5] == "yes", backend: f.count == 7 ? f[6] : nil,
    storage: nil)
}

func captureExists(_ file: URL, allowEmpty: Bool = false) -> Bool {
  guard file.resolvingSymlinksInPath().standardizedFileURL.path == file.path,
    let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .linkCountKey]),
    info.isRegularFile == true, info.linkCount == 1,
    let size = info.fileSize, size > 0 || allowEmpty
  else { return false }
  // Result rows are small structural records, but a performance row also
  // carries the exact positional measurement and its sealed unit. The value
  // alone may occupy the measurement wire format's 2,048 digits; the row's
  // machine, build and unit binding needs bounded room beyond those digits.
  // Keeping the row cap explicit prevents unbounded adapter output without
  // truncating the largest measurement the wire contract accepts.
  return file.pathExtension == "log" || size <= resultRowMaximumBytes
}

/// Maximum bytes of one structural result row. Exact positional measurements
/// consume most of this bound; the rest is their machine, build, trial and unit
/// binding. Logs are bounded by their case-specific evidence format instead.
let resultRowMaximumBytes = 4096

// The build column binds a result to the measured software. Only the Tarwin
// rows carry the Tarwin build identifier. The hypervisor `bare-metal`
// comparator is the nonvirtualized Linux workload on the same reference
// machine: using the same Linux workload on both sides isolates virtualization
// overhead instead of measuring a different userland. Every Linux, io_uring,
// filesystem, KVM and bare-metal comparator therefore carries the inventory's
// Linux build identifier.
func evidenceBuild(_ ref: Reference, system: String) -> String {
  system == "tarwin" ? ref.tarwin : ref.linux
}

func evidence(_ root: String, _ ref: Reference, _ key: String, _ system: String, _ trial: Int)
  -> String?
{
  let dir = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
  let stem = dir.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("\(system)-\(trial)")
  for ext in ["log", "tsv"] {
    guard captureExists(stem.appendingPathExtension(ext)) else { return nil }
  }
  guard let text = try? String(contentsOf: stem.appendingPathExtension("tsv"), encoding: .utf8)
  else { return nil }
  // Exactly one logical TSV record. A single terminal LF is conventional but
  // optional; leading records, blank records and CR line endings are not.
  var lines = text.components(separatedBy: "\n")
  if lines.count == 2 && lines[1].isEmpty { lines.removeLast() }
  guard lines.count == 1, !lines[0].contains("\r") else { return nil }
  let fields = lines[0].components(separatedBy: "\t")
  let binding = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, system,
    evidenceBuild(ref, system: system), String(trial),
  ]
  guard fields.count == 9, fields.prefix(8).elementsEqual(binding) else { return nil }
  return fields.last
}

// Performance measurements carry a tenth field with the exact unit selected
// by the controller's sealed definition. Without that binding the numeric
// value is typeless: an adapter could report time-per-operation where the
// budget requires operations-per-time and still produce a positive decimal
// measurement. Scoring parses that decimal exactly after this unit binding.
func measurementEvidence(
  _ root: String, _ ref: Reference, _ key: String, _ system: String, _ trial: Int,
  unit: String
) -> String? {
  let dir = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
  let stem = dir.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("\(system)-\(trial)")
  let file = stem.appendingPathExtension("tsv")
  guard captureExists(stem.appendingPathExtension("log")), captureExists(file),
    let text = try? String(contentsOf: file, encoding: .utf8)
  else { return nil }
  var lines = text.components(separatedBy: "\n")
  if lines.count == 2 && lines[1].isEmpty { lines.removeLast() }
  guard lines.count == 1, !lines[0].contains("\r") else { return nil }
  let fields = lines[0].components(separatedBy: "\t")
  let binding = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, system,
    evidenceBuild(ref, system: system), String(trial),
  ]
  guard fields.count == 10, fields.prefix(8).elementsEqual(binding), fields[9] == unit
  else { return nil }
  return fields[8]
}

enum Verdict: String {
  case passed = "PASS"
  case missed = "FAIL"
  case missing = "NOT VERIFIED"
}

/// Selects the stronger independently measured Linux file-system comparator
/// for one metadata operation. The operation is already fixed by the budget
/// key; this comparison chooses ext4 or btrfs by the exact tenth-power form
/// of its ten-run geometric mean, never by a rounded host floating-point
/// mean. For a throughput gate the stronger comparator is the larger product;
/// for a latency or power gate it is the smaller one.
func bestFilesystemBaseline(
  ext4: [ExactDecimalMeasurement], btrfs: [ExactDecimalMeasurement], lowerIsBetter: Bool
) -> [ExactDecimalMeasurement]? {
  guard let ext4Product = exactMeasurementProduct(ext4),
    let btrfsProduct = exactMeasurementProduct(btrfs)
  else { return nil }
  let ordering = ExactDecimalMeasurement.compare(ext4Product, btrfsProduct)
  if ordering == .equal { return ext4 }
  let ext4IsStronger = lowerIsBetter ? ordering == .less : ordering == .greater
  return ext4IsStronger ? ext4 : btrfs
}

/// Cross-row performance evidence inspection shared by final scoring and
/// laboratory preflight. `.valid` means the complete ten-trial population is
/// structurally present and uses one contradictions-free measurement method;
/// whether its exact geometric mean meets the budget remains a separate
/// scoring decision.
enum PerformanceSeriesInspection {
  case missing
  case methodFailed
  case valid([String: [ExactDecimalMeasurement]])
}

func inspectPerformanceSeries(
  root: String, ref: Reference, budget: Budget, collection: UUID
) -> PerformanceSeriesInspection {
  let comparators =
    budget.baseline == "best-fs"
    ? ["linux-ext4", "linux-btrfs"]
    : budget.baseline == "absolute" ? [] : [budget.baseline]
  let systems = ["tarwin"] + comparators
  guard ref.target == .physical,
    let methodFacts = performanceMethodFacts(root: root, ref: ref, collection: collection),
    linuxComparatorEvidence(root: root, ref: ref, collection: collection) != nil
  else {
    // Physical performance rows are meaningless apart from the sealed method
    // artifacts and the digest-bound mainline-Linux comparator provenance.
    // Scoring still reports this as missing evidence rather than a failed
    // measurement because the contradiction-free method table itself is
    // absent or malformed.
    return .missing
  }
  guard let method = methodFacts[budget.name],
    let machineProcessors = referenceLogicalCPUs(root: root, ref: ref, collection: collection)
  else { return .missing }
  var values: [String: [ExactDecimalMeasurement]] = [:]
  var healths: [PerformanceHealth] = []
  var missing = false
  var methodFailed = false
  for system in systems {
    var measurements: [ExactDecimalMeasurement] = []
    for trial in 1...10 {
      guard
        let text = measurementEvidence(root, ref, budget.name, system, trial, unit: budget.unit),
        let value = exactPositiveMeasurement(text),
        let health = performanceHealth(
          root: root, ref: ref, key: budget.name, system: system, trial: trial,
          unit: budget.unit, collection: collection)
      else {
        missing = true
        continue
      }
      let probeMeasurementMatches =
        budget.name != "probe.trivial-ns"
        || (health.probeOverheadDifferenceNanoseconds.map {
          exactDecimalMeasurementEqualsUInt64Quotient(
            value, numerator: $0, denominator: probeTrivialOverheadRounds)
        } ?? false)
      if !health.healthy(key: budget.name) || !method.matches(health)
        || health.machineProcessors != machineProcessors || !probeMeasurementMatches
      { methodFailed = true }
      healths.append(health)
      measurements.append(value)
    }
    values[system] = measurements
  }
  guard !missing else { return .missing }
  guard !methodFailed, performanceSeriesConsistent(healths),
    performanceSeriesHasIndependentExecutions(healths)
  else { return .methodFailed }
  return .valid(values)
}

func budgetVerdict(_ root: String, _ ref: Reference, _ budget: Budget, collection: UUID) -> Verdict {
  let values: [String: [ExactDecimalMeasurement]]
  switch inspectPerformanceSeries(root: root, ref: ref, budget: budget, collection: collection) {
  case .missing: return .missing
  case .methodFailed: return .missed
  case .valid(let inspected): values = inspected
  }
  guard let measured = values["tarwin"] else { return .missing }
  var baseline = [ExactDecimalMeasurement](repeating: .one, count: 10)
  if budget.baseline == "best-fs" {
    guard let ext = values["linux-ext4"], let btrfs = values["linux-btrfs"],
      let selected = bestFilesystemBaseline(
        ext4: ext, btrfs: btrfs, lowerIsBetter: budget.lower)
    else { return .missing }
    baseline = selected
  } else if budget.baseline != "absolute" {
    guard let value = values[budget.baseline] else { return .missing }
    baseline = value
  }
  guard let comparison = exactPerformanceComparison(
    measured: measured, baseline: baseline, budget: budget)
  else { return .missing }
  print("  exact geometric mean comparison: \(comparison)")
  return (budget.lower ? comparison != .greater : comparison != .less) ? .passed : .missed
}
