import Foundation
import Testing

@testable import Acceptance

private func timeFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\ttime-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

private func writeTimeCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  outcome: String = "completed-passed", result: String = "pass", extraRow: String? = nil
) throws {
  let behavior = try #require(timeBehaviorNames[key])
  var lines = [
    "tarwin-time-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "time-behavior\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\ttarwin-time-health")
  lines.append("raw time observations follow")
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

@Test func timeHealthUsesTheSealedCompletionOutcomeForEveryCase() throws {
  for key in timeBehaviorNames.keys {
    let (root, ref, collection) = try timeFixture()
    try writeTimeCapture(root: root, ref: ref, key: key, collection: collection)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
  }

  let failed = try timeFixture()
  try writeTimeCapture(
    root: failed.0, ref: failed.1, key: "time.clock-page", collection: failed.2,
    outcome: "completed-failed")
  #expect(
    suiteVerdict(root: failed.0.path, ref: failed.1, key: "time.clock-page", collection: failed.2)
      == .missed)

  let failedEarly = try timeFixture()
  try writeTimeCapture(
    root: failedEarly.0, ref: failedEarly.1, key: "time.timer-deadlines",
    collection: failedEarly.2, outcome: "failed-incomplete")
  #expect(
    suiteVerdict(
      root: failedEarly.0.path, ref: failedEarly.1, key: "time.timer-deadlines",
      collection: failedEarly.2) == .missed)

  let incomplete = try timeFixture()
  try writeTimeCapture(
    root: incomplete.0, ref: incomplete.1, key: "time.clock-page", collection: incomplete.2,
    outcome: "incomplete")
  #expect(
    suiteVerdict(root: incomplete.0.path, ref: incomplete.1, key: "time.clock-page", collection: incomplete.2)
      == .missing)

  let wrongRow = try timeFixture()
  try writeTimeCapture(
    root: wrongRow.0, ref: wrongRow.1, key: "time.clock-page", collection: wrongRow.2,
    extraRow: "time-behavior\tclock-page\tcompleted-passed")
  #expect(
    suiteVerdict(root: wrongRow.0.path, ref: wrongRow.1, key: "time.clock-page", collection: wrongRow.2)
      == .missing)
}

@Test func timeDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\ttime-definitions\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  for (key, behavior) in timeBehaviorNames {
    #expect(
      text.contains(
        "coverage\t" + key
          + "\ttarwin-time-health\tv1\ttime-behavior:completed-passed\n"))
    #expect(text.contains("time-behavior\t" + behavior + "\trequired\n"))
  }
  #expect(Set(cases().filter { $0.hasPrefix("time.") }) == Set(timeBehaviorNames.keys))
  #expect(Set(timeBehaviorNames.values).count == timeBehaviorNames.count)
}
