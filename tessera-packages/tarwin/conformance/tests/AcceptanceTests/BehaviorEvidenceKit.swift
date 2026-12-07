import Foundation
import Testing

@testable import Acceptance

private func behaviorKitReference() throws -> Reference {
  try #require(reference("physical\taarch64\tbehavior-board\ttarwin-train\tlinux-train\tno\tno\tno\tstorage=none"))
}

private func behaviorInput(
  key: String, outcome: String = "completed-passed",
  outcomes: [String: String]? = nil
) throws -> BehaviorCaptureInput {
  let format = try #require(behaviorEvidenceFormat(key: key))
  return BehaviorCaptureInput(
    key: key,
    outcomes: outcomes ?? Dictionary(
      uniqueKeysWithValues: format.behaviors.map { ($0, outcome) }))
}

private func parsedBehaviorHealth(
  _ text: String, key: String, ref: Reference, collection: UUID
) throws -> CoverageHealth {
  let format = try #require(behaviorEvidenceFormat(key: key))
  return try #require(
    behaviorCoverageHealth(
      lines: text.components(separatedBy: "\n"), key: key, ref: ref,
      collection: collection, format: format))
}

@Test func behaviorCaptureSerializerRoundTripsPassAndExplicitFailureEvidence() throws {
  let ref = try behaviorKitReference()
  let collection = UUID()
  let passingInput = try behaviorInput(key: "memory.cow")
  let passing = try #require(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: passingInput))
  #expect(passing.hasPrefix("tarwin-memory-health\tv1\t26.11.1\n"))
  #expect(passing.contains("\nmemory-behavior\tcopy-on-write\tcompleted-passed\n"))
  #expect(
    try parsedBehaviorHealth(passing, key: "memory.cow", ref: ref, collection: collection).healthy)

  let failingInput = try behaviorInput(key: "memory.cow", outcome: "completed-failed")
  let failing = try #require(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: failingInput))
  let failingHealth = try parsedBehaviorHealth(
    failing, key: "memory.cow", ref: ref, collection: collection)
  #expect(!failingHealth.healthy)

  let row = try #require(
    ReferenceEvidenceKit.behaviorResultRecord(inventoryRow: ref.row, key: "memory.cow", result: "fail"))
  let fields = row.trimmingCharacters(in: .newlines).components(separatedBy: "\t")
  #expect(fields.count == 9)
  #expect(fields[4] == "memory.cow" && fields[5] == "tarwin" && fields[6] == ref.tarwin)
  #expect(fields[8] == "fail")
}

@Test func multiBehaviorCaptureUsesTheCatalogPopulationInCanonicalOrder() throws {
  let ref = try behaviorKitReference()
  let collection = UUID()
  let input = try behaviorInput(key: "boot.ab-fallback")
  let prefix = try #require(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: input))
  let behaviorRows = prefix.components(separatedBy: "\n").filter {
    $0.hasPrefix("boot-ab-fallback\t")
  }
  #expect(
    behaviorRows.map { $0.components(separatedBy: "\t")[1] } == bootABFallbackBehaviors)
  #expect(
    try parsedBehaviorHealth(
      prefix, key: "boot.ab-fallback", ref: ref, collection: collection).healthy)
}

@Test func behaviorSerializerCoversTheRequiredCatalogPopulation() throws {
  let ref = try #require(
    qemuSuiteReference("qemu-suite\tx64\tbehavior-scale\ttrain\tyes\tyes\tvmx"))
  let collection = UUID()
  let keys = requiredCases(ref).filter { behaviorEvidenceFormat(key: $0) != nil }
  #expect(keys.contains("memory.cow"))
  #expect(keys.contains("boot.ab-fallback"))
  #expect(keys.contains("hv.vmx-ept"))
  #expect(!keys.isEmpty)

  for key in keys {
    let input = try behaviorInput(key: key)
    let prefix = try #require(
      ReferenceEvidenceKit.behaviorCapturePrefix(
        inventoryRow: ref.row, collectionID: collection.uuidString, input: input),
      "behavior case \(key) did not serialize")
    let health = try parsedBehaviorHealth(prefix, key: key, ref: ref, collection: collection)
    #expect(health.healthy, "behavior case \(key) did not round-trip as healthy")
  }
}

@Test func behaviorSerializerRejectsIncompleteForeignOrCataloglessEvidence() throws {
  let ref = try behaviorKitReference()
  let collection = UUID().uuidString
  let key = "memory.cow"
  let valid = try behaviorInput(key: key)
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection, input: valid) != nil)

  var missing = valid.outcomes
  missing.removeValue(forKey: "copy-on-write")
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: BehaviorCaptureInput(key: key, outcomes: missing)) == nil)

  var extra = valid.outcomes
  extra["invented-behavior"] = "completed-passed"
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: BehaviorCaptureInput(key: key, outcomes: extra)) == nil)

  let incomplete = try behaviorInput(key: key, outcome: "incomplete")
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection, input: incomplete) == nil)

  let unknown = BehaviorCaptureInput(key: "memory.invented", outcomes: valid.outcomes)
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection, input: unknown) == nil)

  let uninventoried = "physical\taarch64\tuninventoried\ttarwin-train\tlinux-train\tno\tno\tno"
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: uninventoried, collectionID: collection, input: valid) == nil)
  let milestoneQemu = "qemu\taarch64\tmilestone\ttarwin-train"
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: milestoneQemu, collectionID: collection, input: valid) == nil)
}

@Test func behaviorSerializerRejectsCasesOutsideTheInventoryConditionalCatalog() throws {
  let ref = try #require(
    qemuSuiteReference("qemu-suite\taarch64\tconditioned\ttrain\tno\tyes"))
  let input = try behaviorInput(key: "hv.nested")
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: UUID().uuidString, input: input) == nil)
  #expect(
    ReferenceEvidenceKit.behaviorResultRecord(
      inventoryRow: ref.row, key: "hv.nested", result: "pass") == nil)

  let rejectionInput = try behaviorInput(key: "hv.reject-nested")
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: UUID().uuidString, input: rejectionInput) != nil)
}

@Test func behaviorSerializerFollowsInventoryEnrolledNativeStorageCases() throws {
  let row = "physical\tx64\tstorage-board\ttarwin-train\tlinux-train\tno\tno\tno\tvmx\tstorage=nvme,virtio-blk"
  let ref = try #require(reference(row))
  let collection = UUID().uuidString
  for key in [
    "storage.native.nvme.bounded-read-bytes",
    "storage.native.virtio-blk.revoke-before-reuse",
  ] {
    let input = try behaviorInput(key: key)
    #expect(
      ReferenceEvidenceKit.behaviorCapturePrefix(
        inventoryRow: row, collectionID: collection, input: input) != nil)
    #expect(requiredCases(ref).contains(key))
  }

  let unenrolledTransport = try behaviorInput(key: "storage.native.ufs.bounded-read-bytes")
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: row, collectionID: collection, input: unenrolledTransport) == nil)

  let noneRow = "physical\tx64\tstorage-board\ttarwin-train\tlinux-train\tno\tno\tno\tvmx\tstorage=none"
  let enrolledInput = try behaviorInput(key: "storage.native.nvme.bounded-read-bytes")
  #expect(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: noneRow, collectionID: collection, input: enrolledInput) == nil)
}

@Test func behaviorCapturePairPreflightPreservesInterpretableFailEvidence() throws {
  let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: rootURL) }
  let ref = try behaviorKitReference()
  let collection = UUID()
  let key = "loader.image-integrity"
  let input = try behaviorInput(key: key, outcome: "failed-incomplete")
  let prefix = try #require(
    ReferenceEvidenceKit.behaviorCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: input))
  let stem = rootURL.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data((prefix + "raw loader observations\n").utf8).write(
    to: stem.appendingPathExtension("log"))
  let row = try #require(
    ReferenceEvidenceKit.behaviorResultRecord(inventoryRow: ref.row, key: key, result: "fail"))
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))

  #expect(
    ReferenceEvidenceKit.validBehaviorCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key))
  #expect(
    suiteVerdict(root: rootURL.path, ref: ref, key: key, collection: collection) == .missed)
  #expect(
    !ReferenceEvidenceKit.validBehaviorCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: UUID().uuidString,
      key: key))

  // The strict behavior envelope is only a prefix. Without raw target
  // observations it cannot be a capture pair, however canonical the prefix is.
  try Data(prefix.utf8).write(to: stem.appendingPathExtension("log"))
  #expect(
    !ReferenceEvidenceKit.validBehaviorCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key))
}
