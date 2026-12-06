import Foundation

/// The canonical artifact population binding one physical reference machine
/// to the evidence a reviewer needs. The controller does not parse the
/// artifacts themselves: their truth is lab evidence for review, while this
/// harness proves that exactly these immutable bytes were captured with the
/// run and cannot be substituted without breaking the collection receipt.
let referenceEvidenceArtifacts: [(role: String, file: String)] = [
  ("approved-inventory", "approved-inventory.tsv"),
  ("measured-boot-log", "measured-boot.log"),
  ("board-configuration", "board-configuration.bin"),
  ("reference-isa-features", "reference-isa-features.tsv"),
  ("workload-versions", "workload-versions.tsv"),
  ("workload-configuration", "workload-configuration.tsv"),
  ("compiler-options", "compiler-options.txt"),
]

/// Maximum byte count of one bounded review artifact. The same value is
/// sealed in v6 definitions so the laboratory adapter knows the archival
/// contract before collection starts.
let referenceEvidenceArtifactMaximumBytes = 64 * 1024 * 1024

/// §32's machine-wide CPU maximum; the reference feature artifact uses it as
/// the upper bound of a logical CPU population rather than inventing a second
/// machine width.
let referenceMaximumLogicalCPUs: UInt64 = 4096

/// The TVISA target a reference architecture must implement (§5.1). Binding
/// this target in the evidence record prevents an aarch64, x64 or rv64 row
/// from becoming interchangeable laboratory provenance.
func referenceISATarget(_ arch: String) -> String {
  switch arch {
  case "aarch64": return "aarch64.base"
  case "x64": return "x64.v3"
  case "rv64": return "rv64.base"
  default: return "unknown"
  }
}


/// The required reference-ISA feature population of §5.1. TVISA target names
/// cover the baseline target; these rows cover the machine facilities the
/// target table calls out explicitly. x64 virtual-machine evidence uses the
/// inventory's exact VMX or SVM backend rather than accepting a mixture of
/// the two alternatives.
func referenceISAFeatures(arch: String, backend: String?) -> [String] {
  switch arch {
  case "aarch64":
    return [
      "el2", "feat-vhe", "feat-pan", "feat-pan2", "feat-tgran16", "gicv3",
      "generic-timer", "psci-1.1",
    ]
  case "x64":
    let common = [
      "cet-shadow-stack-user", "cet-shadow-stack-supervisor", "ibt-user",
      "ibt-supervisor", "smep", "smap", "umip", "x2apic", "invariant-tsc",
      "tsc-deadline",
    ]
    switch backend {
    case "vmx": return common + ["vmx", "ept", "unrestricted-guest", "posted-interrupts"]
    case "svm": return common + ["svm", "npt", "avic"]
    default: return []
    }
  case "rv64":
    return [
      "rva23s64", "h-extension", "sstc", "svpbmt", "svinval", "svnapot", "sv48",
      "zicfiss", "zicfilp", "ssaia", "imsic", "aplic", "sbi-2.0",
    ]
  default: return []
  }
}

/// Decimal integers in reference evidence are canonical: no leading zeroes,
/// no sign and no floating-point conversion. CPU populations are small enough
/// for exact decimal arithmetic; malformed or overflowing text is not evidence.
private func referenceDecimal(_ text: String) -> UInt64? {
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
    text == "0" || !text.hasPrefix("0")
  else { return nil }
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

/// The exact canonical feature-inventory artifact for one reference and logical
/// CPU population. Keeping its rows exact makes a missing facility
/// machine-detectable instead of hiding it in a prose boot log; optional
/// implementation detail remains review evidence in the board configuration
/// and measured boot log. §5.1 counts a mandatory feature as present only when
/// every core has it, so every row carries the admitted CPU count twice: the
/// population in which the feature was observed and the machine's whole logical
/// CPU population. Equality is machine-checkable evidence; a partial row is a
/// contradiction rather than a weaker pass.
func requiredReferenceISAFeatureEvidence(
  ref: Reference, collection: UUID, logicalCPUs: UInt64
) -> String {
  var lines = [
    "tarwin-reference-isa-features\tv2\t26.11.1",
    "collection\t" + collection.uuidString,
    "arch\t" + ref.arch,
    "isa-target\t" + referenceISATarget(ref.arch),
    "logical-cpus\t" + String(logicalCPUs),
  ]
  if ref.arch == "x64", let backend = ref.backend {
    lines.append("virtualization-backend\t" + backend)
  }
  lines += referenceISAFeatures(arch: ref.arch, backend: ref.backend).map {
    "feature\t" + $0 + "\tpresent\t" + String(logicalCPUs) + "\t" + String(logicalCPUs)
  }
  lines.append("end\ttarwin-reference-isa-features")
  return lines.joined(separator: "\n") + "\n"
}

/// Validates the canonical feature inventory while extracting its claimed CPU
/// population from the artifact itself. The controller cannot know how many
/// logical processors a laboratory machine truly has; it can and does require
/// one bounded positive population and exact all-core rows for every mandatory
/// feature. The receipt then seals those bytes so the population reviewed is
/// the population scored.
func validReferenceISAFeatureEvidence(_ text: String, ref: Reference, collection: UUID) -> Bool {
  guard text.hasSuffix("\n"), !text.contains("\r") else { return false }
  var lines = text.components(separatedBy: "\n")
  guard lines.last == "" else { return false }
  lines.removeLast()
  guard lines.count >= 7,
    lines[0] == "tarwin-reference-isa-features\tv2\t26.11.1",
    lines[1] == "collection\t" + collection.uuidString,
    lines[2] == "arch\t" + ref.arch,
    lines[3] == "isa-target\t" + referenceISATarget(ref.arch)
  else { return false }
  let cpuFields = lines[4].components(separatedBy: "\t")
  guard cpuFields.count == 2, cpuFields[0] == "logical-cpus",
    let logicalCPUs = referenceDecimal(cpuFields[1]),
    logicalCPUs >= 1, logicalCPUs <= referenceMaximumLogicalCPUs
  else { return false }
  let canonical = requiredReferenceISAFeatureEvidence(
    ref: ref, collection: collection, logicalCPUs: logicalCPUs)
  return text == canonical
}

/// Paths below one reference serial directory that the collection receipt
/// seals in addition to every planned result and raw capture.
func referenceEvidenceRelativePaths() -> [String] {
  ["reference/evidence.tsv"]
    + referenceEvidenceArtifacts.map { "reference/" + $0.file }
}

private func regularNonSymlink(_ url: URL, maximum: Int) -> Bool {
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
    info.isRegularFile == true, let size = info.fileSize, size > 0, size <= maximum
  else { return false }
  return true
}

/// Whether one reference artifact exists as archived evidence. Artifacts are
/// bounded so hashing and archival review stay predictable on shared lab
/// machines; a measured boot log that does not fit is truncated evidence and
/// cannot satisfy the binding.
func referenceArtifactExists(_ url: URL) -> Bool {
  regularNonSymlink(url, maximum: referenceEvidenceArtifactMaximumBytes)
}

/// Parses and validates the canonical reference-evidence record. The record
/// itself is intentionally small and exact: the variable audit material lives
/// in the artifact files it names by role. A malformed record, a wrong
/// collection/machine/build binding, a missing artifact or a symlink is not
/// evidence; the controller never guesses which omission was accidental.
func validReferenceEvidence(root: String, ref: Reference, collection: UUID) -> Bool {
  guard ref.target == .physical else { return true }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("reference")
  let url = directory.appendingPathComponent("evidence.tsv")
  guard regularNonSymlink(url, maximum: 16 * 1024),
    let text = try? String(contentsOf: url, encoding: .utf8),
    text.hasSuffix("\n"), !text.contains("\r")
  else { return false }
  var lines = text.components(separatedBy: "\n")
  guard lines.last == "" else { return false }
  lines.removeLast()
  var expected = [
    "tarwin-reference-evidence\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "arch\t" + ref.arch,
    "isa-target\t" + referenceISATarget(ref.arch),
    "serial\t" + ref.serial,
    "tarwin-build\t" + ref.tarwin,
    "linux-build\t" + ref.linux,
  ]
  expected += referenceEvidenceArtifacts.map { "artifact\t" + $0.role }
  expected.append("end\ttarwin-reference-evidence")
  guard lines == expected else { return false }
  guard !referenceISAFeatures(arch: ref.arch, backend: ref.backend).isEmpty,
    referenceEvidenceArtifacts.allSatisfy({
      referenceArtifactExists(directory.appendingPathComponent($0.file))
    }), let isaText = try? String(
      contentsOf: directory.appendingPathComponent("reference-isa-features.tsv"), encoding: .utf8)
  else { return false }
  return validReferenceISAFeatureEvidence(isaText, ref: ref, collection: collection)
}
