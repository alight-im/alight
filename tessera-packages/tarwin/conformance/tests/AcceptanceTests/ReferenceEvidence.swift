import Foundation
import Testing

@testable import Acceptance

private func referenceFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let ref = try #require(reference("physical\taarch64\tboard\ttarwin-build\tlinux-build\tno\tno\tno"))
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  return (root, ref, collection)
}

@Test func physicalReferenceEvidenceBindsMachineAndCanonicalArtifacts() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))
  #expect(referenceEvidenceRelativePaths().count == 1 + referenceEvidenceArtifacts.count)
  #expect(referenceISATarget("aarch64") == "aarch64.base")
  #expect(referenceISATarget("x64") == "x64.v3")
  #expect(referenceISATarget("rv64") == "rv64.base")
  #expect(referenceEvidenceArtifacts.contains { $0.role == "reference-isa-features" })

  let wrongCollection = UUID()
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: wrongCollection))
  let wrongBuild = try #require(
    reference("physical\taarch64\tboard\tother-build\tlinux-build\tno\tno\tno"))
  #expect(!validReferenceEvidence(root: root.path, ref: wrongBuild, collection: collection))
}

@Test func referenceEvidenceRejectsMissingOrForeignArtifactSubstitution() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let artifact = root.appendingPathComponent("board/reference/measured-boot.log")
  let original = try Data(contentsOf: artifact)
  try FileManager.default.removeItem(at: artifact)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  let outside = root.appendingPathComponent("outside")
  try original.write(to: outside)
  try FileManager.default.createSymbolicLink(at: artifact, withDestinationURL: outside)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  try FileManager.default.removeItem(at: artifact)
  try original.write(to: artifact)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  // A hard link is still a link: the artifact must be one immutable archived
  // inode, not another name for laboratory-working bytes outside the receipt.
  try FileManager.default.removeItem(at: artifact)
  try FileManager.default.linkItem(atPath: outside.path, toPath: artifact.path)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))
  try FileManager.default.removeItem(at: artifact)
  try original.write(to: artifact)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  let record = root.appendingPathComponent("board/reference/evidence.tsv")
  let exact = try String(contentsOf: record, encoding: .utf8)
  try exact.replacingOccurrences(of: "approved-inventory", with: "inventory").write(
    to: record, atomically: true, encoding: .utf8)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))
  try exact.replacingOccurrences(of: "isa-target\taarch64.base", with: "isa-target\tx64.v3").write(
    to: record, atomically: true, encoding: .utf8)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))
}

@Test func referenceISAFeatureArtifactRequiresTheExactMandatoryPopulation() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let artifact = root.appendingPathComponent("board/reference/reference-isa-features.tsv")
  let exact = try String(contentsOf: artifact, encoding: .utf8)
  #expect(
    exact == requiredReferenceISAFeatureEvidence(ref: ref, collection: collection, logicalCPUs: 8))
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  try exact.replacingOccurrences(of: "feature\tfeat-vhe\tpresent", with: "feature\tfeat-vhe\tabsent")
    .write(to: artifact, atomically: true, encoding: .utf8)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  try exact.replacingOccurrences(of: "feature\tfeat-vhe\tpresent\t8\t8\n", with: "")
    .write(to: artifact, atomically: true, encoding: .utf8)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  try exact.write(to: artifact, atomically: true, encoding: .utf8)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))
}

@Test func referenceISAFeaturesRequireTheWholeLogicalCPUPopulation() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let artifact = root.appendingPathComponent("board/reference/reference-isa-features.tsv")
  let exact = try String(contentsOf: artifact, encoding: .utf8)
  #expect(exact.contains("logical-cpus\t8\n"))
  #expect(exact.contains("feature\tfeat-vhe\tpresent\t8\t8\n"))
  #expect(validReferenceISAFeatureEvidence(exact, ref: ref, collection: collection))

  let partial = exact.replacingOccurrences(
    of: "feature\tfeat-vhe\tpresent\t8\t8", with: "feature\tfeat-vhe\tpresent\t7\t8")
  #expect(!validReferenceISAFeatureEvidence(partial, ref: ref, collection: collection))
  try partial.write(to: artifact, atomically: true, encoding: .utf8)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  for count in ["0", "4097", "08", "not-a-count"] {
    let malformed = exact.replacingOccurrences(
      of: "logical-cpus\t8", with: "logical-cpus\t" + count)
    #expect(!validReferenceISAFeatureEvidence(malformed, ref: ref, collection: collection))
  }
  let v1 = exact.replacingOccurrences(
    of: "tarwin-reference-isa-features\tv2", with: "tarwin-reference-isa-features\tv1")
  #expect(!validReferenceISAFeatureEvidence(v1, ref: ref, collection: collection))

  let atLimit = requiredReferenceISAFeatureEvidence(
    ref: ref, collection: collection, logicalCPUs: referenceMaximumLogicalCPUs)
  #expect(validReferenceISAFeatureEvidence(atLimit, ref: ref, collection: collection))
  for cpus in [0, referenceMaximumLogicalCPUs + 1] {
    let outside = requiredReferenceISAFeatureEvidence(
      ref: ref, collection: collection, logicalCPUs: cpus)
    #expect(!validReferenceISAFeatureEvidence(outside, ref: ref, collection: collection))
  }
}

@Test func performanceMethodArtifactsRequireTheExactBudgetPopulation() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let facts = try #require(performanceMethodFacts(root: root.path, ref: ref, collection: collection))
  #expect(facts.count == budgets(ref.battery).count)
  #expect(
    facts["metadata.lookup"]
      == PerformanceMethodFacts(
        workload: "reference-workload", workloadVersion: "1.0",
        configuration: referenceTestDigest("reference configuration for metadata.lookup"), compiler: "-",
        compilerOptions: "-"))
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  let versions = root.appendingPathComponent("board/reference/workload-versions.tsv")
  let exactVersions = try String(contentsOf: versions, encoding: .utf8)
  let missingRow = exactVersions.replacingOccurrences(
    of: "budget\tmetadata.lookup\treference-workload\t1.0\n", with: "")
  try missingRow.write(to: versions, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) == nil)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  let substitutedWorkload = exactVersions.replacingOccurrences(
    of: "budget\tfio.read4k.q1\tfio\t1.0", with: "budget\tfio.read4k.q1\tlookalike\t1.0")
  try substitutedWorkload.write(to: versions, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) == nil)

  try exactVersions.write(to: versions, atomically: true, encoding: .utf8)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  // Battery references have additional power budgets in the middle of the
  // canonical performance table, not as an adapter-chosen appendix.
  let batteryRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: batteryRoot, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: batteryRoot) }
  let batteryRef = try #require(
    reference("physical\taarch64\tbattery-board\ttarwin-build\tlinux-build\tyes\tno\tno"))
  try writeReferenceEvidence(root: batteryRoot, ref: batteryRef, collection: collection)
  let batteryFacts = try #require(
    performanceMethodFacts(root: batteryRoot.path, ref: batteryRef, collection: collection))
  #expect(batteryFacts.count == budgets(true).count)
  #expect(batteryFacts["power.idle"] != nil)
}

@Test func performanceMethodArtifactsCarryReviewableCanonicalInputs() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let configurations = root.appendingPathComponent("board/reference/workload-configuration.tsv")
  let exactConfiguration = try String(contentsOf: configurations, encoding: .utf8)
  let row = try #require(
    exactConfiguration.components(separatedBy: "\n").first {
      $0.hasPrefix("budget\tmetadata.lookup\t")
    })
  let fields = row.components(separatedBy: "\t")
  #expect(fields.count == 5 && fields.last == "configuration-utf8-hex")
  let payload = fields[3]
  var bytes: [UInt8] = []
  var index = payload.startIndex
  while index < payload.endIndex {
    let next = payload.index(index, offsetBy: 2)
    bytes.append(try #require(UInt8(payload[index..<next], radix: 16)))
    index = next
  }
  #expect(String(decoding: bytes, as: UTF8.self) == "reference configuration for metadata.lookup")

  // Empty is a legitimate canonical configuration rather than a missing
  // field: its digest is the SHA-256 empty-message digest and its hex payload
  // is the empty string between two tabs.
  let emptyDigest = Data().withUnsafeBytes { performanceSHA256Hex($0) }
  #expect(emptyDigest == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
  try exactConfiguration.replacingOccurrences(
    of: "\t" + fields[2] + "\t" + fields[3] + "\t",
    with: "\t" + emptyDigest + "\t\t"
  ).write(to: configurations, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) != nil)
  try exactConfiguration.write(to: configurations, atomically: true, encoding: .utf8)

  try exactConfiguration.replacingOccurrences(
    of: fields[3], with: String(fields[3].dropLast())
  ).write(to: configurations, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) == nil)
  try exactConfiguration.write(to: configurations, atomically: true, encoding: .utf8)

  // Hex shape alone is insufficient: the payload must be reviewable UTF-8,
  // even when its digest is correctly computed over those non-UTF-8 bytes.
  let invalidUTF8Digest = Data([0xff]).withUnsafeBytes { performanceSHA256Hex($0) }
  try exactConfiguration.replacingOccurrences(
    of: "\t" + fields[2] + "\t" + fields[3] + "\t",
    with: "\t" + invalidUTF8Digest + "\tff\t"
  ).write(to: configurations, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) == nil)
  try exactConfiguration.write(to: configurations, atomically: true, encoding: .utf8)

  // A syntactically valid digest that does not match the decoded payload is
  // malformed method evidence, not a legitimate alternative configuration.
  try exactConfiguration.replacingOccurrences(
    of: "\t" + fields[2] + "\t", with: "\t" + String(repeating: "c", count: 64) + "\t"
  ).write(to: configurations, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) == nil)
  try exactConfiguration.write(to: configurations, atomically: true, encoding: .utf8)

  let compilers = root.appendingPathComponent("board/reference/compiler-options.txt")
  let exactCompilers = try String(contentsOf: compilers, encoding: .utf8)
  let compilerRow = try #require(
    exactCompilers.components(separatedBy: "\n").first { $0.hasPrefix("budget\tspec2017.rate\t") })
  let compilerFields = compilerRow.components(separatedBy: "\t")
  try exactCompilers.replacingOccurrences(
    of: compilerRow,
    with: compilerRow.replacingOccurrences(
      of: "\t" + compilerFields[3] + "\t", with: "\t" + String(repeating: "c", count: 64) + "\t")
  ).write(to: compilers, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) == nil)
  try exactCompilers.write(to: compilers, atomically: true, encoding: .utf8)

  try exactCompilers.replacingOccurrences(
    of: "budget\tspec2017.rate\treference-compiler",
    with: "budget\tspec2017.rate\t-"
  ).write(to: compilers, atomically: true, encoding: .utf8)
  #expect(performanceMethodFacts(root: root.path, ref: ref, collection: collection) == nil)
  try exactCompilers.write(to: compilers, atomically: true, encoding: .utf8)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))
}

@Test func x64ReferenceISAEvidenceUsesTheDeclaredBackendExactly() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let vmx = try #require(reference("physical\tx64\tboard\tt\tl\tno\tno\tno\tvmx"))
  let svm = try #require(reference("physical\tx64\tboard\tt\tl\tno\tno\tno\tsvm"))
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: vmx, collection: collection)
  #expect(validReferenceEvidence(root: root.path, ref: vmx, collection: collection))
  #expect(!validReferenceEvidence(root: root.path, ref: svm, collection: collection))

  let artifact = root.appendingPathComponent("board/reference/reference-isa-features.tsv")
  let text = try String(contentsOf: artifact, encoding: .utf8)
  #expect(text.contains("virtualization-backend\tvmx"))
  #expect(text.contains("feature\tposted-interrupts\tpresent"))
  #expect(!text.contains("feature\tavic\tpresent"))
}

@Test func physicalDefinitionsSealTheReferenceEvidencePopulation() throws {
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tno\tno\tvmx"))
  let text = requiredDefinitions(ref, run: UUID())
  #expect(text.contains("reference-isa\tx64\tx64.v3\treference-isa-features\tv2\tlogical-cpus-required\n"))
  #expect(text.contains("reference-isa-cpus\tlogical-cpus\tdecimal-positive\tmaximum\t4096\n"))
  #expect(text.contains("reference-platform-format\ttarwin-platform-capabilities\tv1\tcollection-arch-serial-bound\tcanonical-row-order\t"))
  #expect(text.contains("reference-platform-requirement\tfirmware\tuefi-2.9-secure-boot-acpi-6.4|soc-verified-boot-devicetree-0.4\n"))
  #expect(text.contains("reference-platform-requirement\tmachine\t"))
  #expect(text.contains("reference-platform-requirement\tentropy\tisa-bound-direct-source-or-platform-device\n"))
  #expect(text.contains("reference-isa-backend\tvmx\n"))
  #expect(text.contains("reference-isa-feature\tposted-interrupts\tpresent\tall-cores\n"))
  #expect(!text.contains("reference-isa-feature\tavic\tpresent\tall-cores\n"))
  let row = try #require(
    text.components(separatedBy: "\n").first { $0.hasPrefix("reference-evidence\t") })
  #expect(row.contains("tarwin-reference-evidence"))
  for artifact in referenceEvidenceArtifacts {
    #expect(row.contains(artifact.role))
    #expect(
      text.contains(
        "reference-artifact\t" + artifact.role + "\t" + artifact.file
          + "\tregular-nonempty\t67108864\n"))
  }
}

@Test func referenceArtifactsAreSealedIntoTheCollectionReceipt() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tyes\tno\tvmx"))
  let id = try #require(archiveID(root.path, [ref], create: true))
  for sample in samples(ref) {
    let url = root.appendingPathComponent(ref.serial).appendingPathComponent(sample.stem)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    for ext in ["log", "tsv"] {
      try Data("fixture capture".utf8).write(to: url.appendingPathExtension(ext))
    }
  }

  // Without the machine-binding evidence even a clean adapter cannot collect.
  #expect(!collect(try acceptanceTool("true"), root.path, ref, id))
  try writeReferenceEvidence(root: root, ref: ref, collection: id)
  #expect(collect(try acceptanceTool("true"), root.path, ref, id))
  #expect(completedCollection(root.path, ref, id))

  let artifact = root.appendingPathComponent("board/reference/workload-versions.tsv")
  try Data("substituted after sealing".utf8).write(to: artifact)
  #expect(!completedCollection(root.path, ref, id))
}

@Test func platformCapabilitiesRequireExactMandatoryMachineEvidence() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let artifact = root.appendingPathComponent("board/reference/platform-capabilities.tsv")
  let exact = try String(contentsOf: artifact, encoding: .utf8)
  let facts = try #require(platformCapabilityEvidence(exact, ref: ref, collection: collection))
  #expect(facts.firmwareKind == "uefi")
  #expect(facts.tableKind == "acpi")
  #expect(facts.memoryBytes == 16 * (1 << 30))
  #expect(facts.storageBytes == 512_000_000_000)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  // Versions are semantic minima, not strings the adapter can weaken by one
  // component while preserving a plausible row shape.
  for (field, weak) in [
    ("firmware-version\t2.9", "firmware-version\t2.8"),
    ("table-version\t6.4", "table-version\t6.3"),
    ("storage-version\t1.4", "storage-version\t1.3"),
  ] {
    let mutated = exact.replacingOccurrences(of: field, with: weak)
    #expect(platformCapabilityEvidence(mutated, ref: ref, collection: collection) == nil)
  }

  // The firmware/table pairings are conditional requirements: neither an
  // ACPI platform without UEFI nor a devicetree platform without verified
  // SoC boot can be reshaped into compliant evidence by changing one row.
  let acpiWithoutUEFI = exact.replacingOccurrences(
    of: "firmware-kind\tuefi", with: "firmware-kind\tsoc-verified-boot")
  #expect(platformCapabilityEvidence(acpiWithoutUEFI, ref: ref, collection: collection) == nil)
  let partialIOMMU = exact.replacingOccurrences(
    of: "iommu-coverage\tall-dma-capable", with: "iommu-coverage\tmost-devices")
  #expect(platformCapabilityEvidence(partialIOMMU, ref: ref, collection: collection) == nil)

  // The rows are canonical evidence, not an unordered property bag: a pure
  // permutation is a malformed artifact so two laboratories cannot produce
  // different representations of identical facts.
  let permuted = exact.replacingOccurrences(
    of: "firmware-kind\tuefi\nfirmware-version\t2.9",
    with: "firmware-version\t2.9\nfirmware-kind\tuefi")
  #expect(platformCapabilityEvidence(permuted, ref: ref, collection: collection) == nil)

  try exact.replacingOccurrences(of: "random-source\tfeat-rng\n", with: "").write(
    to: artifact, atomically: true, encoding: .utf8)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))
  try exact.write(to: artifact, atomically: true, encoding: .utf8)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))
}

@Test func platformMemoryEvidenceEnforcesTheMachineRoleMinimum() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let exact = try String(
    contentsOf: root.appendingPathComponent("board/reference/platform-capabilities.tsv"),
    encoding: .utf8)
  let eightGiB = exact.replacingOccurrences(
    of: "memory-bytes\t17179869184", with: "memory-bytes\t8589934592")
  let phoneFacts = try #require(platformCapabilityEvidence(eightGiB, ref: ref, collection: collection))
  #expect(phoneFacts.memorySufficient(role: "phone"))
  #expect(phoneFacts.memorySufficient(role: "tablet"))
  #expect(!phoneFacts.memorySufficient(role: "laptop"))
  #expect(!phoneFacts.memorySufficient(role: "server"))

  let belowPhoneMinimum = exact.replacingOccurrences(
    of: "memory-bytes\t17179869184", with: "memory-bytes\t8589934591")
  #expect(platformCapabilityEvidence(belowPhoneMinimum, ref: ref, collection: collection) == nil)

  // The architectural physical-memory ceiling is a hard upper bound even for
  // a laboratory's claim: one byte beyond it is not a Tarwin machine.
  let beyondArchitecturalMemory = exact.replacingOccurrences(
    of: "memory-bytes\t17179869184", with: "memory-bytes\t4503599627370497")
  #expect(
    platformCapabilityEvidence(beyondArchitecturalMemory, ref: ref, collection: collection) == nil)
}

@Test func approvedInventoryArtifactIsTheExactCollectionManifest() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let artifact = root.appendingPathComponent("board/reference/approved-inventory.tsv")
  let manifest = try Data(contentsOf: root.appendingPathComponent("collection.tsv"))
  let archivedInventory = try Data(contentsOf: artifact)
  #expect(archivedInventory == manifest)
  #expect(validApprovedInventoryArtifact(root: root.path, ref: ref))
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  // A subset, an unsorted equivalent or even one whitespace mutation is a
  // different approved machine population and must not survive validation.
  try Data((String(decoding: manifest, as: UTF8.self) + " ").utf8).write(to: artifact)
  #expect(!validApprovedInventoryArtifact(root: root.path, ref: ref))
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))
  try manifest.write(to: artifact)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))
}

@Test func platformEvidenceKeepsArchitectureSpecificInterfacesOnTheirISA() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let exact = try String(
    contentsOf: root.appendingPathComponent("board/reference/platform-capabilities.tsv"),
    encoding: .utf8)
  #expect(platformCapabilityEvidence(exact, ref: ref, collection: collection) != nil)

  // An IOMMU row is not a generic badge. SMMUv3 is the Arm machine interface,
  // VT-d/AMD-Vi are x64 interfaces and the RISC-V IOMMU belongs to rv64.
  let x64Ref = try #require(reference("physical\tx64\tboard\tt\tl\tno\tno\tno\tvmx"))
  #expect(platformCapabilityEvidence(exact, ref: x64Ref, collection: collection) == nil)
  let intel = exact.replacingOccurrences(of: "iommu-kind\tsmmuv3", with: "iommu-kind\tintel-vtd-scalable")
  #expect(platformCapabilityEvidence(intel, ref: ref, collection: collection) == nil)
  let intelX64WrongEntropy = intel.replacingOccurrences(of: "arch\taarch64", with: "arch\tx64")
  #expect(platformCapabilityEvidence(intelX64WrongEntropy, ref: x64Ref, collection: collection) == nil)
  let intelX64 = intelX64WrongEntropy.replacingOccurrences(
    of: "random-source\tfeat-rng", with: "random-source\trdseed")
  #expect(platformCapabilityEvidence(intelX64, ref: x64Ref, collection: collection) != nil)

  // Direct entropy instructions are ISA evidence exactly like the IOMMU
  // interface. TPM and SoC TRNG remain valid platform devices on every ISA,
  // but FEAT_RNG, RDSEED and Zkr cannot move across architectures.
  #expect(platformRandomSources(arch: "aarch64") == ["feat-rng", "tpm", "soc-trng"])
  #expect(platformRandomSources(arch: "x64") == ["rdseed", "tpm", "soc-trng"])
  #expect(platformRandomSources(arch: "rv64") == ["zkr", "tpm", "soc-trng"])
  let impossibleArmEntropy = exact.replacingOccurrences(
    of: "random-source\tfeat-rng", with: "random-source\trdseed")
  #expect(platformCapabilityEvidence(impossibleArmEntropy, ref: ref, collection: collection) == nil)
  let platformEntropy = exact.replacingOccurrences(
    of: "random-source\tfeat-rng", with: "random-source\ttpm")
  #expect(platformCapabilityEvidence(platformEntropy, ref: ref, collection: collection) != nil)

  // The alternate compliant firmware/table and storage branches remain exact
  // rather than becoming free-form prose.
  var soc = exact.replacingOccurrences(of: "firmware-kind\tuefi", with: "firmware-kind\tsoc-verified-boot")
  soc = soc.replacingOccurrences(of: "firmware-version\t2.9", with: "firmware-version\t-")
  soc = soc.replacingOccurrences(of: "firmware-verification\tsecure-boot", with: "firmware-verification\tverified-boot")
  soc = soc.replacingOccurrences(of: "table-kind\tacpi", with: "table-kind\tdevicetree")
  soc = soc.replacingOccurrences(of: "table-version\t6.4", with: "table-version\t0.4")
  #expect(platformCapabilityEvidence(soc, ref: ref, collection: collection) != nil)

  var ufs = exact.replacingOccurrences(of: "storage-kind\tnvme", with: "storage-kind\tufs")
  ufs = ufs.replacingOccurrences(of: "storage-version\t1.4", with: "storage-version\t4.0")
  #expect(platformCapabilityEvidence(ufs, ref: ref, collection: collection) != nil)
  let mixedGeneration = ufs.replacingOccurrences(of: "storage-version\t4.0", with: "storage-version\t3.1")
  #expect(platformCapabilityEvidence(mixedGeneration, ref: ref, collection: collection) == nil)
}

@Test func linuxComparatorArtifactBindsKernelConfigurationAndToolchain() throws {
  let (root, ref, collection) = try referenceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let artifact = root.appendingPathComponent("board/reference/linux-comparator-build.tsv")
  let exact = try String(contentsOf: artifact, encoding: .utf8)
  let evidence = try #require(linuxComparatorEvidence(exact, ref: ref, collection: collection))
  #expect(evidence.kernelVersion == "6.18.0")
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  let wrongBuild = exact.replacingOccurrences(of: "linux-build\tlinux-build", with: "linux-build\tother-linux")
  #expect(linuxComparatorEvidence(wrongBuild, ref: ref, collection: collection) == nil)
  try wrongBuild.write(to: artifact, atomically: true, encoding: .utf8)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))

  for replacement in [
    ("kernel-series\tmainline-stable", "kernel-series\tdistribution"),
    ("kernel-version\t6.18.0", "kernel-version\tlinux-6.18.0"),
    ("kernel-version\t6.18.0", "kernel-version\t6.18.0-rc1"),
  ] {
    let malformed = exact.replacingOccurrences(of: replacement.0, with: replacement.1)
    #expect(linuxComparatorEvidence(malformed, ref: ref, collection: collection) == nil)
  }

  // An empty payload is not a reviewable kernel configuration or upstream
  // provenance reference, even when its empty-string digest is arithmetically
  // consistent. This rejects evidence that omits the very artifact review is
  // supposed to inspect.
  func payloadBlanked(_ prefix: String, digestAware: Bool) -> String {
    exact.components(separatedBy: "\n").map { line in
      guard line.hasPrefix(prefix + "\t") else { return line }
      var fields = line.components(separatedBy: "\t")
      if digestAware, fields.count == 4 {
        fields[1] = Data().withUnsafeBytes { performanceSHA256Hex($0) }
        fields[2] = ""
      } else if !digestAware, fields.count == 3 {
        fields[1] = ""
      }
      return fields.joined(separator: "\t")
    }.joined(separator: "\n")
  }
  #expect(linuxComparatorEvidence(
    payloadBlanked("kernel-configuration", digestAware: true), ref: ref, collection: collection) == nil)
  for prefix in ["kernel-release-reference", "kernel-configuration-reference"] {
    #expect(linuxComparatorEvidence(
      payloadBlanked(prefix, digestAware: false), ref: ref, collection: collection) == nil)
  }

  // The digest is evidence about the decoded canonical bytes, not an opaque
  // adapter label. A valid-looking but nonmatching digest invalidates the
  // artifact even if every row otherwise keeps its shape.
  let row = try #require(exact.components(separatedBy: "\n").first {
    $0.hasPrefix("kernel-configuration\t")
  })
  let digest = try #require(row.components(separatedBy: "\t").dropFirst().first)
  let mismatched = exact.replacingOccurrences(
    of: "kernel-configuration\t" + digest,
    with: "kernel-configuration\t" + String(repeating: "c", count: 64))
  #expect(linuxComparatorEvidence(mismatched, ref: ref, collection: collection) == nil)
  try exact.write(to: artifact, atomically: true, encoding: .utf8)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))
}

@Test func batteryFormFactorsCannotOptOutOfBatteryGates() {
  for role in ["phone", "tablet", "laptop"] {
    #expect(platformRoleRequiresBattery(role))
  }
  for role in ["desktop", "development-board", "server", "console", "other", ""] {
    #expect(!platformRoleRequiresBattery(role))
  }
}
