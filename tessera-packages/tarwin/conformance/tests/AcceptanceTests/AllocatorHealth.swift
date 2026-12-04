import Foundation
import Testing

@testable import Acceptance

private func allocatorFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tallocator-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

private func writeAllocatorCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  outcome: String = "completed-passed", result: String = "pass", extraRow: String? = nil
) throws {
  let behavior = try #require(allocatorBehaviorNames[key])
  var lines = [
    "tarwin-allocator-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "allocator-behavior\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\ttarwin-allocator-health")
  lines.append("raw allocator observations follow")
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

@Test func allocatorHealthUsesTheSealedCompletionOutcomeForEveryCase() throws {
  for (key, behavior) in allocatorBehaviorNames {
    let (root, ref, collection) = try allocatorFixture()
    try writeAllocatorCapture(root: root, ref: ref, key: key, collection: collection)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
    #expect(!behavior.isEmpty)
  }

  let failed = try allocatorFixture()
  try writeAllocatorCapture(
    root: failed.0, ref: failed.1, key: "allocator.type-isolation", collection: failed.2,
    outcome: "completed-failed")
  #expect(
    suiteVerdict(
      root: failed.0.path, ref: failed.1, key: "allocator.type-isolation", collection: failed.2)
      == .missed)

  let failedEarly = try allocatorFixture()
  try writeAllocatorCapture(
    root: failedEarly.0, ref: failedEarly.1, key: "allocator.zero-tag-quarantine",
    collection: failedEarly.2, outcome: "failed-incomplete")
  #expect(
    suiteVerdict(
      root: failedEarly.0.path, ref: failedEarly.1, key: "allocator.zero-tag-quarantine",
      collection: failedEarly.2) == .missed)

  let incomplete = try allocatorFixture()
  try writeAllocatorCapture(
    root: incomplete.0, ref: incomplete.1, key: "allocator.failure", collection: incomplete.2,
    outcome: "incomplete")
  #expect(
    suiteVerdict(
      root: incomplete.0.path, ref: incomplete.1, key: "allocator.failure", collection: incomplete.2)
      == .missing)

  let wrongRow = try allocatorFixture()
  try writeAllocatorCapture(
    root: wrongRow.0, ref: wrongRow.1, key: "allocator.failure", collection: wrongRow.2,
    extraRow: "allocator-behavior\tfailure\tcompleted-passed")
  #expect(
    suiteVerdict(
      root: wrongRow.0.path, ref: wrongRow.1, key: "allocator.failure", collection: wrongRow.2)
      == .missing)
}

@Test func allocatorDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tallocator-definitions\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  for (key, behavior) in allocatorBehaviorNames {
    #expect(
      text.contains(
        "coverage\t" + key
          + "\ttarwin-allocator-health\tv1\tallocator-behavior:completed-passed\n"))
    #expect(text.contains("allocator-behavior\t" + behavior + "\trequired\n"))
  }
  #expect(Set(allocatorBehaviorNames.keys).count == 3)
  #expect(Set(allocatorBehaviorNames.values).count == 3)
}
