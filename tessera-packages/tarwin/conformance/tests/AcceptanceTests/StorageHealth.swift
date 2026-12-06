import Foundation
import Testing

@testable import Acceptance

private func storageFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tstorage-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

func writeStorageCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  outcome: String = "completed-passed", result: String = "pass", extraRow: String? = nil
) throws {
  let behavior = try #require(storageBehaviorName(key))
  var lines = [
    "tarwin-storage-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "storage-behavior\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\ttarwin-storage-health")
  lines.append("raw storage observations follow")
  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let tsv = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1", result,
  ].joined(separator: "\t")
  try Data(tsv.utf8).write(to: stem.appendingPathExtension("tsv"))
}

@Test func storageHealthUsesTheSealedCompletionOutcomeForEveryCase() throws {
  for key in Array(storageBehaviorNames.keys) + ["storage.native.nvme.bounded-read-bytes"] {
    let (root, ref, collection) = try storageFixture()
    try writeStorageCapture(root: root, ref: ref, key: key, collection: collection)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
  }
  #expect(storageBehaviorName("storage.native.virtio-blk.revoke-before-reuse") == "virtio-blk-revoke-before-reuse")

  let failed = try storageFixture()
  try writeStorageCapture(
    root: failed.0, ref: failed.1, key: "storage.power-cut", collection: failed.2,
    outcome: "completed-failed")
  #expect(
    suiteVerdict(root: failed.0.path, ref: failed.1, key: "storage.power-cut", collection: failed.2)
      == .missed)

  let failedEarly = try storageFixture()
  try writeStorageCapture(
    root: failedEarly.0, ref: failedEarly.1, key: "storage.encryption",
    collection: failedEarly.2, outcome: "failed-incomplete")
  #expect(
    suiteVerdict(
      root: failedEarly.0.path, ref: failedEarly.1, key: "storage.encryption",
      collection: failedEarly.2) == .missed)

  let incomplete = try storageFixture()
  try writeStorageCapture(
    root: incomplete.0, ref: incomplete.1, key: "storage.qos", collection: incomplete.2,
    outcome: "incomplete")
  #expect(
    suiteVerdict(root: incomplete.0.path, ref: incomplete.1, key: "storage.qos", collection: incomplete.2)
      == .missing)

  let wrongRow = try storageFixture()
  try writeStorageCapture(
    root: wrongRow.0, ref: wrongRow.1, key: "storage.power-cut", collection: wrongRow.2,
    extraRow: "storage-behavior\tcrash-consistency-power-cut\tcompleted-passed")
  #expect(
    suiteVerdict(root: wrongRow.0.path, ref: wrongRow.1, key: "storage.power-cut", collection: wrongRow.2)
      == .missing)
}

@Test func storageDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tstorage-definitions\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  for (key, behavior) in storageBehaviorNames {
    #expect(
      text.contains(
        "coverage\t" + key
          + "\ttarwin-storage-health\tv1\tstorage-behavior:completed-passed\n"))
    #expect(text.contains("storage-behavior\t" + behavior + "\trequired\n"))
  }
  #expect(Set(storageBehaviorNames.keys).isSubset(of: Set(cases())))
  #expect(Set(storageBehaviorNames.values).count == storageBehaviorNames.count)
}
