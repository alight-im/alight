import Foundation
import TarwinSecurity

/// The canonical artifact population binding one physical reference machine
/// to the evidence a reviewer needs. The controller does not parse the
/// opaque hardware artifacts themselves: their truth is lab evidence for
/// review, while this harness proves that exactly these immutable bytes were
/// captured with the run and cannot be substituted without breaking the
/// collection receipt. The ISA and performance-method artifacts are not
/// opaque: their machine-readable rows are validated exactly and cross-bound
/// to the measurements they describe.
let referenceEvidenceArtifacts: [(role: String, file: String)] = [
  ("approved-inventory", "approved-inventory.tsv"),
  ("measured-boot-log", "measured-boot.log"),
  ("board-configuration", "board-configuration.bin"),
  ("reference-isa-features", "reference-isa-features.tsv"),
  ("platform-capabilities", "platform-capabilities.tsv"),
  ("workload-versions", "workload-versions.tsv"),
  ("workload-configuration", "workload-configuration.tsv"),
  ("compiler-options", "compiler-options.txt"),
  ("linux-comparator-build", "linux-comparator-build.tsv"),
]

/// Maximum byte count of one bounded review artifact. The same value is
/// sealed in v8 definitions so the laboratory adapter knows the archival
/// contract before collection starts.
let referenceEvidenceArtifactMaximumBytes = 64 * 1024 * 1024

/// §32's machine-wide CPU maximum; the reference feature artifact uses it as
/// the upper bound of a logical CPU population rather than inventing a second
/// machine width.
let referenceMaximumLogicalCPUs: UInt64 = 4096

/// The performance-method facts one budget series must use in every capture.
/// The facts come from the sealed reference artifacts, not from another copy
/// of the workload table: the artifacts are the laboratory's reviewable
/// statement of exactly which workload version, canonical configuration and
/// compiler options produced the archived measurements.
struct PerformanceMethodFacts: Equatable {
  let workload: String
  let workloadVersion: String
  let configuration: String
  let compiler: String
  let compilerOptions: String

  /// Whether one capture's strict health prefix is the same measurement
  /// method the sealed artifacts declare for its budget. A mismatch is a
  /// method failure, not merely missing archive structure: the capture and
  /// the sealed method evidence contradict one another.
  func matches(_ health: PerformanceHealth) -> Bool {
    workload == health.workload && workloadVersion == health.workloadVersion
      && configuration == health.configuration && compiler == health.compiler
      && compilerOptions == health.compilerOptions
  }
}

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

func referenceLowerHexDigest(_ text: String) -> Bool {
  text.utf8.count == 64
    && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

/// Lowercase hexadecimal is the artifact-safe encoding used for reviewable
/// configuration and compiler-option bytes. Requiring an even number of
/// lowercase digits keeps the field one-line, canonical and decodable without
/// admitting control characters or ambiguous case variants. Empty is valid:
/// it is the canonical statement that a workload has no configuration bytes,
/// or that a compiler invocation uses no additional options.
private func referenceHexPayload(_ text: String) -> Bool {
  text.utf8.count % 2 == 0
    && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

private func referenceHexNibble(_ byte: UInt8) -> UInt8? {
  if (48...57).contains(byte) { return byte - 48 }
  if (97...102).contains(byte) { return byte - 87 }
  return nil
}

/// Decodes the canonical lowercase-hex payload after shape validation. A
/// payload carries reviewable UTF-8 configuration bytes without admitting tab
/// or newline structure into the TSV artifact.
func referenceHexPayloadBytes(_ text: String) -> [UInt8]? {
  guard referenceHexPayload(text) else { return nil }
  let hex = Array(text.utf8)
  var bytes: [UInt8] = []
  bytes.reserveCapacity(hex.count / 2)
  for index in stride(from: 0, to: hex.count, by: 2) {
    guard let high = referenceHexNibble(hex[index]), let low = referenceHexNibble(hex[index + 1])
    else { return nil }
    bytes.append(high << 4 | low)
  }
  return bytes
}

func referenceLowerHex(_ bytes: [UInt8]) -> String {
  let digits = Array("0123456789abcdef".utf8)
  var output = ""
  output.reserveCapacity(bytes.count * 2)
  for byte in bytes {
    output.append(Character(UnicodeScalar(digits[Int(byte >> 4)])))
    output.append(Character(UnicodeScalar(digits[Int(byte & 15)])))
  }
  return output
}

/// SHA-256 of one complete method-artifact payload as lowercase hexadecimal.
/// The performance prefix carries this digest so large canonical options do
/// not have to be repeated in every trial; the artifact carries the payload
/// itself for review and the controller recomputes the binding rather than
/// trusting the adapter's use of the word “digest”.
func performanceSHA256Hex(_ bytes: UnsafeRawBufferPointer) -> String {
  var digest = [UInt8](repeating: 0, count: 32)
  digest.withUnsafeMutableBytes { output in
    TarwinSecurity.sha256(bytes, into: output)
  }
  return referenceLowerHex(digest)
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
/// the population scored. Returning the population lets limit and performance
/// evidence cross-bind their own machine-width claims to the same artifact
/// rather than treating two independently invented numbers as consistent.
func referenceISALogicalCPUs(_ text: String, ref: Reference, collection: UUID) -> UInt64? {
  guard text.hasSuffix("\n"), !text.contains("\r") else { return nil }
  var lines = text.components(separatedBy: "\n")
  guard lines.last == "" else { return nil }
  lines.removeLast()
  guard lines.count >= 7,
    lines[0] == "tarwin-reference-isa-features\tv2\t26.11.1",
    lines[1] == "collection\t" + collection.uuidString,
    lines[2] == "arch\t" + ref.arch,
    lines[3] == "isa-target\t" + referenceISATarget(ref.arch)
  else { return nil }
  let cpuFields = lines[4].components(separatedBy: "\t")
  guard cpuFields.count == 2, cpuFields[0] == "logical-cpus",
    let logicalCPUs = referenceDecimal(cpuFields[1]),
    logicalCPUs >= 1, logicalCPUs <= referenceMaximumLogicalCPUs
  else { return nil }
  let canonical = requiredReferenceISAFeatureEvidence(
    ref: ref, collection: collection, logicalCPUs: logicalCPUs)
  return text == canonical ? logicalCPUs : nil
}

func validReferenceISAFeatureEvidence(_ text: String, ref: Reference, collection: UUID) -> Bool {
  referenceISALogicalCPUs(text, ref: ref, collection: collection) != nil
}

/// The logical processor population sealed in one physical reference's
/// machine-readable ISA evidence, or nil when that artifact itself is absent
/// or malformed. This is the canonical machine width for evidence that claims
/// to have run on every processor or normalized a rate per core.
func referenceLogicalCPUs(root: String, ref: Reference, collection: UUID) -> UInt64? {
  guard ref.target == .physical else { return nil }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("reference")
  guard let text = referenceArtifactText(directory, "reference-isa-features.tsv") else { return nil }
  return referenceISALogicalCPUs(text, ref: ref, collection: collection)
}

/// Paths below one reference serial directory that the collection receipt
/// seals in addition to every planned result and raw capture.
func referenceEvidenceRelativePaths() -> [String] {
  ["reference/evidence.tsv"]
    + referenceEvidenceArtifacts.map { "reference/" + $0.file }
}

func regularUnlinkedFile(_ url: URL, maximum: Int) -> Bool {
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .linkCountKey]),
    info.isRegularFile == true, info.linkCount == 1,
    let size = info.fileSize, size > 0, size <= maximum
  else { return false }
  return true
}

/// Whether one reference artifact exists as archived evidence. Artifacts are
/// bounded so hashing and archival review stay predictable on shared lab
/// machines; a measured boot log that does not fit is truncated evidence and
/// cannot satisfy the binding. Refusing additional directory entries for the
/// same inode keeps the sealed artifact immutable: a hard link outside the
/// receipt would let laboratory-working bytes change after the receipt was
/// written.
func referenceArtifactExists(_ url: URL) -> Bool {
  regularUnlinkedFile(url, maximum: referenceEvidenceArtifactMaximumBytes)
}

func referenceArtifactText(_ directory: URL, _ file: String) -> String? {
  let url = directory.appendingPathComponent(file)
  guard regularUnlinkedFile(url, maximum: referenceEvidenceArtifactMaximumBytes),
    let text = try? String(contentsOf: url, encoding: .utf8)
  else { return nil }
  return text
}

/// Extracts the budget rows of one exact machine-readable method artifact
/// after validating its collection, architecture and serial binding. The row
/// order is significant and is checked by the caller against the controller's
/// canonical budget order; extra rows are impossible because the row count is
/// exact. This strict shape lets the adapter choose method facts while denying
/// it any freedom over which budgets those facts describe.
private func performanceArtifactRows(
  _ text: String, name: String, ref: Reference, collection: UUID
) -> [String]? {
  guard text.hasSuffix("\n"), !text.contains("\r") else { return nil }
  var lines = text.components(separatedBy: "\n")
  guard lines.last == "" else { return nil }
  lines.removeLast()
  guard lines.count >= 5,
    lines[0] == name + "\tv1\t26.11.1",
    lines[1] == "collection\t" + collection.uuidString,
    lines[2] == "arch\t" + ref.arch,
    lines[3] == "serial\t" + ref.serial,
    lines.last == "end\t" + name
  else { return nil }
  return Array(lines.dropFirst(4).dropLast())
}

/// Parses the three sealed performance-method artifacts into one fact table.
/// `workload-versions.tsv` names the exact workload identity and version of
/// every budget; `workload-configuration.tsv` names the configuration digest
/// and carries the reviewable canonical configuration bytes as lowercase
/// hexadecimal UTF-8; `compiler-options.txt` does the same for compiler
/// identity, options digest and reviewable options bytes. The budgets are the
/// physical target's canonical budget list in controller order. The adapter
/// chooses facts such as versions and configuration, but it cannot omit a
/// budget, use a substitute for a workload §34.2 names, or leave a
/// compiler-bound benchmark without toolchain evidence.
func performanceMethodFacts(
  versionsText: String, configurationsText: String, compilersText: String,
  ref: Reference, collection: UUID
) -> [String: PerformanceMethodFacts]? {
  guard ref.target == .physical,
    let versionRows = performanceArtifactRows(
      versionsText, name: "tarwin-workload-versions", ref: ref, collection: collection),
    let configurationRows = performanceArtifactRows(
      configurationsText, name: "tarwin-workload-configuration", ref: ref,
      collection: collection),
    let compilerRows = performanceArtifactRows(
      compilersText, name: "tarwin-compiler-options", ref: ref, collection: collection)
  else { return nil }

  let keys = budgets(ref.battery).map(\.name)
  guard versionRows.count == keys.count, configurationRows.count == keys.count,
    compilerRows.count == keys.count
  else { return nil }
  var workloads: [String: (workload: String, version: String)] = [:]
  var configurations: [String: String] = [:]
  var compilers: [String: (compiler: String, options: String)] = [:]

  for (row, key) in zip(versionRows, keys) {
    let fields = row.components(separatedBy: "\t")
    guard fields.count == 4, fields[0] == "budget", fields[1] == key,
      safeID(fields[2]), safeID(fields[3]),
      performanceRequiredWorkload(key).map({ $0 == fields[2] }) ?? true
    else { return nil }
    workloads[key] = (workload: fields[2], version: fields[3])
  }
  for (row, key) in zip(configurationRows, keys) {
    let fields = row.components(separatedBy: "\t")
    guard fields.count == 5, fields[0] == "budget", fields[1] == key,
      referenceLowerHexDigest(fields[2]),
      let payload = referenceHexPayloadBytes(fields[3]),
      fields[4] == "configuration-utf8-hex"
    else { return nil }
    let digest = payload.withUnsafeBytes { performanceSHA256Hex($0) }
    guard digest == fields[2], String(bytes: payload, encoding: .utf8) != nil else { return nil }
    configurations[key] = fields[2]
  }
  for (row, key) in zip(compilerRows, keys) {
    let fields = row.components(separatedBy: "\t")
    guard fields.count == 6, fields[0] == "budget", fields[1] == key,
      fields[2] == "-" || safeID(fields[2]),
      fields[5] == "options-utf8-hex"
    else { return nil }
    if fields[2] == "-" {
      guard fields[3] == "-", fields[4] == "-", !performanceCompilerBound(key)
      else { return nil }
    } else {
      guard referenceLowerHexDigest(fields[3]),
        let payload = referenceHexPayloadBytes(fields[4])
      else { return nil }
      let digest = payload.withUnsafeBytes { performanceSHA256Hex($0) }
      guard digest == fields[3], String(bytes: payload, encoding: .utf8) != nil else { return nil }
    }
    compilers[key] = (compiler: fields[2], options: fields[3])
  }

  var facts: [String: PerformanceMethodFacts] = [:]
  for key in keys {
    guard let workload = workloads[key], let configuration = configurations[key],
      let compiler = compilers[key]
    else { return nil }
    facts[key] = PerformanceMethodFacts(
      workload: workload.workload, workloadVersion: workload.version,
      configuration: configuration, compiler: compiler.compiler,
      compilerOptions: compiler.options)
  }
  return facts
}

/// Reads and parses the three sealed performance-method artifacts for one
/// physical reference. Keeping the text parser separate lets canonical
/// serializers round-trip their output through exactly the controller's
/// semantic checks without writing temporary evidence.
func performanceMethodFacts(
  root: String, ref: Reference, collection: UUID
) -> [String: PerformanceMethodFacts]? {
  guard ref.target == .physical else { return nil }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("reference")
  guard
    let versionsText = referenceArtifactText(directory, "workload-versions.tsv"),
    let configurationsText = referenceArtifactText(directory, "workload-configuration.tsv"),
    let compilersText = referenceArtifactText(directory, "compiler-options.txt")
  else { return nil }
  return performanceMethodFacts(
    versionsText: versionsText, configurationsText: configurationsText,
    compilersText: compilersText, ref: ref, collection: collection)
}

/// Validates only the small canonical reference-evidence record. Keeping this
/// validation separate lets the complete controller gate and the laboratory
/// preflight use one implementation while still reporting whether failure is
/// the binding record itself or one of the artifacts it names.
func validReferenceEvidenceRecord(root: String, ref: Reference, collection: UUID) -> Bool {
  guard ref.target == .physical else { return true }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("reference")
  let url = directory.appendingPathComponent("evidence.tsv")
  guard regularUnlinkedFile(url, maximum: 16 * 1024),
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
  return lines == expected
}

/// Parses and validates the canonical reference-evidence record and every
/// artifact it names. A malformed record, a wrong collection/machine/build
/// binding, a missing artifact or a symlink is not evidence; the controller
/// never guesses which omission was accidental.
func validReferenceEvidence(root: String, ref: Reference, collection: UUID) -> Bool {
  guard ref.target == .physical else { return true }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("reference")
  guard validReferenceEvidenceRecord(root: root, ref: ref, collection: collection),
    !referenceISAFeatures(arch: ref.arch, backend: ref.backend).isEmpty,
    referenceEvidenceArtifacts.allSatisfy({
      referenceArtifactExists(directory.appendingPathComponent($0.file))
    }), let isaText = try? String(
      contentsOf: directory.appendingPathComponent("reference-isa-features.tsv"), encoding: .utf8)
  else { return false }
  return validReferenceISAFeatureEvidence(isaText, ref: ref, collection: collection)
    && performanceMethodFacts(root: root, ref: ref, collection: collection) != nil
    && platformCapabilityEvidence(root: root, ref: ref, collection: collection) != nil
    && linuxComparatorEvidence(root: root, ref: ref, collection: collection) != nil
    && validApprovedInventoryArtifact(root: root, ref: ref)
}
