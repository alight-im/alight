import Foundation
import Testing

@testable import Acceptance

private func bootUpdateFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tboot-update-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

private func writeBootUpdateCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  outcome: String = "completed-passed", result: String = "pass", extraRow: String? = nil
) throws {
  let behavior = try #require(bootUpdateBehaviorNames[key])
  var lines = [
    "tarwin-boot-update-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "boot-update-behavior\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\ttarwin-boot-update-health")
  lines.append("raw boot observations follow")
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

@Test func bootUpdateHealthUsesTheSealedCompletionOutcomeForEveryCase() throws {
  for key in bootUpdateBehaviorNames.keys {
    let (root, ref, collection) = try bootUpdateFixture()
    try writeBootUpdateCapture(root: root, ref: ref, key: key, collection: collection)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
  }

  let failed = try bootUpdateFixture()
  try writeBootUpdateCapture(
    root: failed.0, ref: failed.1, key: "boot.rollback", collection: failed.2,
    outcome: "completed-failed")
  #expect(
    suiteVerdict(root: failed.0.path, ref: failed.1, key: "boot.rollback", collection: failed.2)
      == .missed)

  let failedEarly = try bootUpdateFixture()
  try writeBootUpdateCapture(
    root: failedEarly.0, ref: failedEarly.1, key: "boot.live-update", collection: failedEarly.2,
    outcome: "failed-incomplete")
  #expect(
    suiteVerdict(root: failedEarly.0.path, ref: failedEarly.1, key: "boot.live-update", collection: failedEarly.2)
      == .missed)

  let incomplete = try bootUpdateFixture()
  try writeBootUpdateCapture(
    root: incomplete.0, ref: incomplete.1, key: "boot.recovery", collection: incomplete.2,
    outcome: "incomplete")
  #expect(
    suiteVerdict(root: incomplete.0.path, ref: incomplete.1, key: "boot.recovery", collection: incomplete.2)
      == .missing)

  let duplicate = try bootUpdateFixture()
  try writeBootUpdateCapture(
    root: duplicate.0, ref: duplicate.1, key: "boot.soft-reboot", collection: duplicate.2,
    extraRow: "boot-update-behavior\tsoft-reboot\tcompleted-passed")
  #expect(
    suiteVerdict(root: duplicate.0.path, ref: duplicate.1, key: "boot.soft-reboot", collection: duplicate.2)
      == .missing)
}

@Test func bootUpdateDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tboot-update-definitions\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  for (key, behavior) in bootUpdateBehaviorNames {
    #expect(
      text.contains(
        "coverage\t" + key
          + "\ttarwin-boot-update-health\tv1\tboot-update-behavior:completed-passed\n"))
    #expect(text.contains("boot-update-behavior\t" + behavior + "\trequired\n"))
  }
  let bootKeys = Set(cases().filter { $0.hasPrefix("boot.") }).subtracting(["boot.ab-fallback"])
  #expect(bootKeys == Set(bootUpdateBehaviorNames.keys))
  #expect(Set(bootUpdateBehaviorNames.values).count == bootUpdateBehaviorNames.count)
}
