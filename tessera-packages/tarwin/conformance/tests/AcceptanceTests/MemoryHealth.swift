import Foundation
import Testing

@testable import Acceptance

private func memoryFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tmemory-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

func writeMemoryCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  outcome: String = "completed-passed", result: String = "pass", extraRow: String? = nil
) throws {
  let behavior = try #require(memoryBehaviorNames[key])
  var lines = [
    "tarwin-memory-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "memory-behavior\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\ttarwin-memory-health")
  lines.append("raw memory observations follow")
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

@Test func memoryHealthUsesTheSealedCompletionOutcomeForEveryCase() throws {
  for key in memoryBehaviorNames.keys {
    let (root, ref, collection) = try memoryFixture()
    try writeMemoryCapture(root: root, ref: ref, key: key, collection: collection)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
  }

  let failed = try memoryFixture()
  try writeMemoryCapture(
    root: failed.0, ref: failed.1, key: "memory.cow", collection: failed.2,
    outcome: "completed-failed")
  #expect(
    suiteVerdict(root: failed.0.path, ref: failed.1, key: "memory.cow", collection: failed.2)
      == .missed)

  let failedEarly = try memoryFixture()
  try writeMemoryCapture(
    root: failedEarly.0, ref: failedEarly.1, key: "memory.compression-swap",
    collection: failedEarly.2, outcome: "failed-incomplete")
  #expect(
    suiteVerdict(
      root: failedEarly.0.path, ref: failedEarly.1, key: "memory.compression-swap",
      collection: failedEarly.2) == .missed)

  let incomplete = try memoryFixture()
  try writeMemoryCapture(
    root: incomplete.0, ref: incomplete.1, key: "memory.sva", collection: incomplete.2,
    outcome: "incomplete")
  #expect(
    suiteVerdict(root: incomplete.0.path, ref: incomplete.1, key: "memory.sva", collection: incomplete.2)
      == .missing)

  let wrongRow = try memoryFixture()
  try writeMemoryCapture(
    root: wrongRow.0, ref: wrongRow.1, key: "memory.tags", collection: wrongRow.2,
    extraRow: "memory-behavior\ttags\tcompleted-passed")
  #expect(
    suiteVerdict(root: wrongRow.0.path, ref: wrongRow.1, key: "memory.tags", collection: wrongRow.2)
      == .missing)
}

@Test func memoryDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tmemory-definitions\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  for (key, behavior) in memoryBehaviorNames {
    #expect(
      text.contains(
        "coverage\t" + key
          + "\ttarwin-memory-health\tv1\tmemory-behavior:completed-passed\n"))
    #expect(text.contains("memory-behavior\t" + behavior + "\trequired\n"))
  }
  #expect(Set(cases().filter { $0.hasPrefix("memory.") }) == Set(memoryBehaviorNames.keys))
  #expect(Set(memoryBehaviorNames.values).count == memoryBehaviorNames.count)
}
