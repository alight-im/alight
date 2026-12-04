import Foundation
import Testing

@testable import Acceptance

private func bootFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tboot-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

private func writeBootCapture(
  root: URL, ref: Reference, collection: UUID, result: String = "pass",
  outcomes: [String]? = nil, omitLast: Bool = false, duplicateFirst: Bool = false
) throws {
  let key = "boot.ab-fallback"
  var lines = [
    "tarwin-boot-ab-fallback-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
  ]
  let values = outcomes ?? bootABFallbackBehaviors.map { _ in "completed-passed" }
  var rows = zip(bootABFallbackBehaviors, values).map { "boot-ab-fallback\t\($0)\t\($1)" }
  if omitLast, !rows.isEmpty { rows.removeLast() }
  if duplicateFirst, let first = rows.first { rows.insert(first, at: 0) }
  lines += rows
  lines.append("end\ttarwin-boot-ab-fallback-health")
  lines.append("raw boot transcript follows")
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

@Test func bootABFallbackHealthRequiresEverySealedBehaviorToCompleteAndPass() throws {
  let (root, ref, collection) = try bootFixture()
  try writeBootCapture(root: root, ref: ref, collection: collection)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "boot.ab-fallback", collection: collection) == .passed)

  let failed = try bootFixture()
  try writeBootCapture(
    root: failed.0, ref: failed.1, collection: failed.2,
    outcomes: ["completed-passed", "completed-failed", "completed-passed", "completed-passed"])
  #expect(suiteVerdict(root: failed.0.path, ref: failed.1, key: "boot.ab-fallback", collection: failed.2) == .missed)

  let failedEarly = try bootFixture()
  try writeBootCapture(
    root: failedEarly.0, ref: failedEarly.1, collection: failedEarly.2,
    outcomes: ["completed-passed", "failed-incomplete", "completed-passed", "completed-passed"])
  #expect(suiteVerdict(root: failedEarly.0.path, ref: failedEarly.1, key: "boot.ab-fallback", collection: failedEarly.2) == .missed)

  let incomplete = try bootFixture()
  try writeBootCapture(
    root: incomplete.0, ref: incomplete.1, collection: incomplete.2,
    outcomes: ["completed-passed", "incomplete", "completed-passed", "completed-passed"])
  #expect(suiteVerdict(root: incomplete.0.path, ref: incomplete.1, key: "boot.ab-fallback", collection: incomplete.2) == .missing)

  let missingRow = try bootFixture()
  try writeBootCapture(root: missingRow.0, ref: missingRow.1, collection: missingRow.2, omitLast: true)
  #expect(suiteVerdict(root: missingRow.0.path, ref: missingRow.1, key: "boot.ab-fallback", collection: missingRow.2) == .missing)

  let duplicate = try bootFixture()
  try writeBootCapture(root: duplicate.0, ref: duplicate.1, collection: duplicate.2, duplicateFirst: true)
  #expect(suiteVerdict(root: duplicate.0.path, ref: duplicate.1, key: "boot.ab-fallback", collection: duplicate.2) == .missing)
}

@Test func bootABFallbackDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\trv64\tboot-definitions\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  #expect(text.contains("coverage\tboot.ab-fallback\ttarwin-boot-ab-fallback-health\tv1\tboot-ab-fallback:completed-passed\n"))
  for behavior in bootABFallbackBehaviors {
    #expect(text.contains("boot-ab-fallback\t" + behavior + "\trequired\n"))
  }
  #expect(Set(bootABFallbackBehaviors).count == bootABFallbackBehaviors.count)
}
