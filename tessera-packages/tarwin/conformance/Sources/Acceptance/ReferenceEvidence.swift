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

/// The exact canonical feature-inventory artifact for one reference. Keeping
/// this artifact exact makes a missing facility machine-detectable instead of
/// hiding it in a prose boot log; optional implementation detail remains
/// review evidence in the board configuration and measured boot log.
func requiredReferenceISAFeatureEvidence(ref: Reference, collection: UUID) -> String {
  var lines = [
    "tarwin-reference-isa-features\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "arch\t" + ref.arch,
    "isa-target\t" + referenceISATarget(ref.arch),
  ]
  if ref.arch == "x64", let backend = ref.backend {
    lines.append("virtualization-backend\t" + backend)
  }
  lines += referenceISAFeatures(arch: ref.arch, backend: ref.backend).map {
    "feature\t" + $0 + "\tpresent"
  }
  lines.append("end\ttarwin-reference-isa-features")
  return lines.joined(separator: "\n") + "\n"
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
  return isaText == requiredReferenceISAFeatureEvidence(ref: ref, collection: collection)
}
