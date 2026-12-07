import Foundation

/// §5.2's machine minima in exact bytes. Memory uses binary GiB because the
/// normative table says GiB; storage uses decimal GB because the table says
/// GB. Keeping the conversion beside the parser prevents a floating-point or
/// unit confusion in every consumer.
let platformPhoneOrTabletMemoryMinimumBytes: UInt64 = 8 * (1 << 30)
let platformMemoryMinimumBytes: UInt64 = 16 * (1 << 30)
let platformStorageMinimumBytes: UInt64 = 256_000_000_000

/// Machine-readable §5.2 platform capability evidence for one physical
/// reference. The artifact cannot prove what the laboratory machine truly
/// contains; it makes the operator's claim exact, complete and reviewable,
/// and lets the controller reject evidence that omits a mandatory component
/// or itself contradicts a normative minimum. Exact versions and byte counts
/// remain available for audit instead of being hidden in a prose board
/// description.
struct PlatformCapabilityEvidence: Equatable {
  let firmwareKind: String
  let firmwareVersion: String
  let firmwareVerification: String
  let tableKind: String
  let tableVersion: String
  let iommuKind: String
  let rootOfTrust: String
  let memoryBytes: UInt64
  let storageKind: String
  let storageVersion: String
  let storageBytes: UInt64
  let randomSource: String

  /// The minimum memory §5.2 permits for the machine role established by the
  /// separate form-factor evidence. Phones and tablets may have 8 GiB; every
  /// other device role needs 16 GiB.
  func memorySufficient(role: String) -> Bool {
    return memoryBytes >= (role == "phone" || role == "tablet"
      ? platformPhoneOrTabletMemoryMinimumBytes : platformMemoryMinimumBytes)
  }
}

/// Phone, tablet and laptop reference machines are battery devices by
/// definition. The inventory's battery flag controls whether the §34.2
/// battery power gates enter the collection plan, so the controller must not
/// let those roles opt out through `battery no` while independently sealed
/// form-factor evidence calls the machine a battery form factor.
func platformRoleRequiresBattery(_ role: String) -> Bool {
  role == "phone" || role == "tablet" || role == "laptop"
}

/// The complete machine-role vocabulary §36.2/W10 can classify. A capture
/// may use `other`, but it may not invent a narrower or broader role outside
/// the controller-sealed population.
let platformFormFactorRoles = [
  "desktop", "laptop", "development-board", "server", "phone", "tablet", "console", "other",
]

/// The canonical strict prefix of one physical form-factor capture. The TSV
/// result row already says which role the adapter claims; this prefix binds
/// that same claim to the collection, architecture, Tarwin build and approved
/// machine identity. The inventory serial is that approved identity: it is
/// the stable physical-machine name the train owner approved across reboots,
/// not a decorative hostname inferred after the fact. `observation complete`
/// certifies that the laboratory finished the finite physical inspection or
/// inventory observation before archiving it; raw machine notes must follow
/// the terminator so a header-only fixture cannot masquerade as a capture.
func requiredFormFactorEvidence(
  ref: Reference, collection: UUID, role: String
) -> String {
  [
    "tarwin-form-factor-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + roleKey,
    "arch\t" + ref.arch,
    "serial\t" + ref.serial,
    "build\t" + ref.tarwin,
    "machine-identity\t" + ref.serial,
    "form-factor\t" + role,
    "observation\tcomplete",
    "end\ttarwin-form-factor-health",
  ].joined(separator: "\n") + "\n"
}

/// Validates the machine-readable half of the form-factor capture and
/// cross-binds it to the TSV result row. The controller cannot prove what the
/// laboratory saw, but it can prevent the role used for W10, memory-floor and
/// battery-gate scoring from being a free-floating result beside unrelated or
/// header-only capture bytes. Malformed or contradictory capture structure is
/// missing evidence; once the role is established, a platform minimum that
/// contradicts it is a failure scored by the caller.
func formFactorEvidence(root: String, ref: Reference, collection: UUID) -> String? {
  guard ref.target == .physical,
    let result = evidence(root, ref, roleKey, "tarwin", 1),
    platformFormFactorRoles.contains(result)
  else { return nil }
  guard let text = strictCapturePrefixText(
    root: root, ref: ref, key: roleKey, marker: "end\ttarwin-form-factor-health",
    maximumBytes: 16 * 1024, requiresRawSuffix: true)
  else { return nil }
  return text == requiredFormFactorEvidence(ref: ref, collection: collection, role: result)
    ? result : nil
}

private func platformDecimal(_ text: String) -> UInt64? {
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

/// Parses a canonical decimal `major.minor` version without floating-point
/// rounding. Versions in platform evidence are exact review facts, not
/// measurements, so leading zeroes and extra components are malformed rather
/// than equivalent spellings.
private func platformVersion(_ text: String) -> (major: UInt64, minor: UInt64)? {
  let parts = text.components(separatedBy: ".")
  guard parts.count == 2, let major = platformDecimal(parts[0]),
    let minor = platformDecimal(parts[1])
  else { return nil }
  return (major, minor)
}

private func versionAtLeast(_ text: String, _ major: UInt64, _ minor: UInt64) -> Bool {
  guard let version = platformVersion(text) else { return false }
  return version.major > major || (version.major == major && version.minor >= minor)
}

private func platformArtifactLines(_ text: String) -> [String]? {
  guard text.hasSuffix("\n"), !text.contains("\r") else { return nil }
  var lines = text.components(separatedBy: "\n")
  guard lines.last == "" else { return nil }
  lines.removeLast()
  return lines
}

/// Hardware entropy vocabulary that can exist on one reference ISA. TPM and
/// SoC TRNG evidence are platform devices and therefore architecture-neutral;
/// the direct CPU instructions or ISA extensions are not. Cross-binding this
/// row prevents impossible evidence such as RDSEED on aarch64 from passing as
/// a generic hardware-random claim.
func platformRandomSources(arch: String) -> [String] {
  switch arch {
  case "aarch64": return ["feat-rng", "tpm", "soc-trng"]
  case "x64": return ["rdseed", "tpm", "soc-trng"]
  case "rv64": return ["zkr", "tpm", "soc-trng"]
  default: return []
  }
}

/// Parses and validates the strict platform-capability artifact. The row
/// population is exact: an adapter may state facts about its machine, but may
/// not omit a mandatory fact, repeat one, use an unknown vocabulary or weaken
/// a conditional pairing (for example ACPI without UEFI, or a devicetree
/// without a verified SoC boot chain). Numeric minima come directly from
/// §5.2; memory-role enforcement is layered on top of this parse because the
/// role itself is separately captured target evidence.
func platformCapabilityEvidence(
  _ text: String, ref: Reference, collection: UUID
) -> PlatformCapabilityEvidence? {
  guard let lines = platformArtifactLines(text), lines.count == 20,
    lines[0] == "tarwin-platform-capabilities\tv1\t26.11.1",
    lines[1] == "collection\t" + collection.uuidString,
    lines[2] == "arch\t" + ref.arch,
    lines[3] == "serial\t" + ref.serial,
    lines.last == "end\ttarwin-platform-capabilities"
  else { return nil }

  var values: [String: String] = [:]
  var rowNames: [String] = []
  for line in lines.dropFirst(4).dropLast() {
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, values[fields[0]] == nil else { return nil }
    values[fields[0]] = fields[1]
    rowNames.append(fields[0])
  }
  let names = [
    "firmware-kind", "firmware-version", "firmware-verification",
    "table-kind", "table-version", "iommu-kind", "iommu-coverage",
    "root-of-trust", "root-of-trust-counters", "root-of-trust-sealed-storage",
    "memory-bytes", "storage-kind", "storage-version", "storage-bytes",
    "random-source",
  ]
  // The fact population is canonical in order as well as content: two
  // artifacts for one machine cannot differ only by a semantically empty
  // permutation, and a reviewer can diff them line for line.
  guard rowNames == names,
    let firmwareKind = values["firmware-kind"],
    let firmwareVersion = values["firmware-version"],
    let firmwareVerification = values["firmware-verification"],
    let tableKind = values["table-kind"],
    let tableVersion = values["table-version"],
    let iommuKind = values["iommu-kind"],
    let rootOfTrust = values["root-of-trust"],
    let memoryBytes = values["memory-bytes"].flatMap(platformDecimal),
    let storageKind = values["storage-kind"],
    let storageVersion = values["storage-version"],
    let storageBytes = values["storage-bytes"].flatMap(platformDecimal),
    let randomSource = values["random-source"]
  else { return nil }

  switch (firmwareKind, firmwareVerification, tableKind) {
  case ("uefi", "secure-boot", "acpi"):
    guard versionAtLeast(firmwareVersion, 2, 9), versionAtLeast(tableVersion, 6, 4)
    else { return nil }
  case ("soc-verified-boot", "verified-boot", "devicetree"):
    guard firmwareVersion == "-", versionAtLeast(tableVersion, 0, 4) else { return nil }
  default:
    return nil
  }
  let architectureIOMMUs: [String]
  switch ref.arch {
  case "aarch64": architectureIOMMUs = ["smmuv3"]
  case "x64": architectureIOMMUs = ["intel-vtd-scalable", "amdvi-v2"]
  case "rv64": architectureIOMMUs = ["riscv-iommu"]
  default: return nil
  }
  guard architectureIOMMUs.contains(iommuKind),
    values["iommu-coverage"] == "all-dma-capable",
    ["tpm2", "dice-secure-element"].contains(rootOfTrust),
    values["root-of-trust-counters"] == "monotonic",
    values["root-of-trust-sealed-storage"] == "present",
    memoryBytes >= platformPhoneOrTabletMemoryMinimumBytes,
    memoryBytes <= 4_503_599_627_370_496,
    storageBytes >= platformStorageMinimumBytes,
    platformRandomSources(arch: ref.arch).contains(randomSource)
  else { return nil }
  switch storageKind {
  case "nvme":
    guard versionAtLeast(storageVersion, 1, 4) else { return nil }
  case "ufs":
    guard versionAtLeast(storageVersion, 4, 0) else { return nil }
  default:
    return nil
  }

  return PlatformCapabilityEvidence(
    firmwareKind: firmwareKind, firmwareVersion: firmwareVersion,
    firmwareVerification: firmwareVerification, tableKind: tableKind,
    tableVersion: tableVersion, iommuKind: iommuKind, rootOfTrust: rootOfTrust,
    memoryBytes: memoryBytes, storageKind: storageKind, storageVersion: storageVersion,
    storageBytes: storageBytes, randomSource: randomSource)
}


/// Canonical platform evidence using the common UEFI/ACPI/NVMe profile. The
/// adapter may replace exact versions, component kinds and capacities with
/// the facts of a different conforming machine; this generator exists so tests
/// and reference adapters do not each reimplement the strict row spelling.
func requiredPlatformCapabilityEvidence(
  ref: Reference, collection: UUID, memoryBytes: UInt64 = 16 * (1 << 30),
  storageBytes: UInt64 = 512_000_000_000
) -> String {
  let iommu =
    switch ref.arch {
    case "aarch64": "smmuv3"
    case "x64": "intel-vtd-scalable"
    case "rv64": "riscv-iommu"
    default: "smmuv3"
    }
  let randomSource =
    switch ref.arch {
    case "aarch64": "feat-rng"
    case "rv64": "zkr"
    default: "rdseed"
    }
  return [
    "tarwin-platform-capabilities\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "arch\t" + ref.arch,
    "serial\t" + ref.serial,
    "firmware-kind\tuefi",
    "firmware-version\t2.9",
    "firmware-verification\tsecure-boot",
    "table-kind\tacpi",
    "table-version\t6.4",
    "iommu-kind\t" + iommu,
    "iommu-coverage\tall-dma-capable",
    "root-of-trust\ttpm2",
    "root-of-trust-counters\tmonotonic",
    "root-of-trust-sealed-storage\tpresent",
    "memory-bytes\t" + String(memoryBytes),
    "storage-kind\tnvme",
    "storage-version\t1.4",
    "storage-bytes\t" + String(storageBytes),
    "random-source\t" + randomSource,
    "end\ttarwin-platform-capabilities",
  ].joined(separator: "\n") + "\n"
}

/// Reads the platform artifact for one reference. As with the ISA feature
/// inventory, a missing, malformed, substituted or symlinked artifact is no
/// evidence at all; scoring never guesses whether an omission was accidental.
func platformCapabilityEvidence(
  root: String, ref: Reference, collection: UUID
) -> PlatformCapabilityEvidence? {
  guard ref.target == .physical else { return nil }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("reference")
  guard let text = referenceArtifactText(directory, "platform-capabilities.tsv") else { return nil }
  return platformCapabilityEvidence(text, ref: ref, collection: collection)
}

/// The canonical inventory artifact is byte-for-byte the collection manifest.
/// A laboratory cannot replace the approved machine population with prose or
/// a subset while keeping the collection receipt intact; every per-reference
/// copy is also identical, so one machine cannot archive a different fleet
/// inventory from another.
func validApprovedInventoryArtifact(root: String, ref: Reference) -> Bool {
  guard ref.target == .physical else { return true }
  let rootURL = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
  let artifact = rootURL.appendingPathComponent(ref.serial)
    .appendingPathComponent("reference").appendingPathComponent("approved-inventory.tsv")
  let manifest = rootURL.appendingPathComponent("collection.tsv")
  guard referenceArtifactExists(artifact),
    let artifactData = try? Data(contentsOf: artifact),
    let manifestData = try? Data(contentsOf: manifest), !manifestData.isEmpty
  else { return false }
  return artifactData == manifestData
}
