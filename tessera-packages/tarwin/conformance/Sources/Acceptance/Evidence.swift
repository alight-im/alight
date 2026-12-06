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

func captureExists(_ file: URL) -> Bool {
  guard file.resolvingSymlinksInPath().standardizedFileURL.path == file.path,
    let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
    info.isRegularFile == true, let size = info.fileSize, size > 0
  else { return false }
  return file.pathExtension == "log" || size <= 2048
}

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
// budget requires operations-per-time and still produce a positive Double.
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

func positive(_ text: String) -> Double? {
  guard let n = Double(text), n > 0, n.isFinite else { return nil }
  return n
}

func geometricMean(_ values: [Double]) -> Double? {
  guard values.count == 10, values.allSatisfy({ $0 > 0 && $0.isFinite }) else { return nil }
  if values.allSatisfy({ $0 == values[0] }) { return values[0] }

  // Work in the values' binary exponent representation. Applying `exp` to a
  // mean natural logarithm can overflow or underflow even though the mean of
  // ten representable positive measurements is itself representable.
  var exponentSum = 0
  var significandLog2Sum = 0.0
  for value in values {
    exponentSum += value.exponent
    significandLog2Sum += log2(value.significand)
  }
  var exponent = exponentSum / 10
  var remainder = exponentSum % 10
  if remainder < 0 {
    // Swift integer division truncates toward zero. The exponent split must
    // instead be a floor division so the fractional binary exponent stays in
    // [0, 1) for both subnormal and large measurements.
    exponent -= 1
    remainder += 10
  }
  var fraction = Double(remainder) / 10 + significandLog2Sum / 10
  if fraction >= 1 {
    exponent += 1
    fraction -= 1
  }
  return scalbn(exp2(fraction), exponent)
}

enum Verdict: String {
  case passed = "PASS"
  case missed = "FAIL"
  case missing = "NOT VERIFIED"
}

func budgetVerdict(_ root: String, _ ref: Reference, _ budget: Budget, collection: UUID) -> Verdict {
  let comparators =
    budget.baseline == "best-fs"
    ? ["linux-ext4", "linux-btrfs"]
    : budget.baseline == "absolute" ? [] : [budget.baseline]
  let systems = ["tarwin"] + comparators
  guard ref.target == .physical,
    let methodFacts = performanceMethodFacts(root: root, ref: ref, collection: collection)
  else {
    // Physical performance rows are meaningless apart from the sealed method
    // artifacts. Scoring still reports this as missing evidence rather than a
    // failed measurement because the contradiction-free method table itself
    // is absent or malformed.
    return .missing
  }
  guard let method = methodFacts[budget.name],
    let machineProcessors = referenceLogicalCPUs(root: root, ref: ref, collection: collection)
  else { return .missing }
  var values: [String: [Double]] = [:]
  var healths: [PerformanceHealth] = []
  var missing = false
  var methodFailed = false
  for system in systems {
    var measurements: [Double] = []
    for trial in 1...10 {
      guard
        let text = measurementEvidence(root, ref, budget.name, system, trial, unit: budget.unit),
        let value = positive(text),
        let health = performanceHealth(
          root: root, ref: ref, key: budget.name, system: system, trial: trial,
          unit: budget.unit, collection: collection)
      else {
        missing = true
        continue
      }
      if !health.healthy(key: budget.name) || !method.matches(health)
        || health.machineProcessors != machineProcessors
      { methodFailed = true }
      healths.append(health)
      measurements.append(value)
    }
    values[system] = measurements
  }
  guard !missing else { return .missing }
  guard !methodFailed, performanceSeriesConsistent(healths),
    performanceSeriesHasIndependentExecutions(healths)
  else { return .missed }
  guard let measured = geometricMean(values["tarwin"] ?? []) else { return .missing }
  var baseline = 1.0
  if budget.baseline == "best-fs" {
    guard let ext = geometricMean(values["linux-ext4"] ?? []),
      let btrfs = geometricMean(values["linux-btrfs"] ?? [])
    else { return .missing }
    baseline = max(ext, btrfs)
  } else if budget.baseline != "absolute" {
    guard let value = geometricMean(values[budget.baseline] ?? []) else { return .missing }
    baseline = value
  }
  print("  geometric mean \(measured); baseline \(baseline)")
  let threshold = baseline * budget.limit
  return (budget.lower ? measured <= threshold : measured >= threshold) ? .passed : .missed
}
