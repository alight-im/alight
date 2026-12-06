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
