import Foundation
import Testing

@testable import Acceptance

private func securityFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tsecurity-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

private func writeSecurityCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  outcome: String = "completed-passed", extraRow: String? = nil
) throws {
  let behavior = try #require(securityBehaviorNames[key])
  var lines = [
    "tarwin-security-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "security-behavior\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\ttarwin-security-health")
  lines.append("raw security observations follow")
  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let tsv = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1", "pass",
  ].joined(separator: "\t")
  try Data(tsv.utf8).write(to: stem.appendingPathExtension("tsv"))
}

@Test func securityHealthUsesTheSealedCompletionOutcome() throws {
  let key = "security.capability-only"
  let passing = try securityFixture()
  try writeSecurityCapture(root: passing.0, ref: passing.1, key: key, collection: passing.2)
  #expect(suiteVerdict(root: passing.0.path, ref: passing.1, key: key, collection: passing.2) == .passed)

  let failed = try securityFixture()
  try writeSecurityCapture(
    root: failed.0, ref: failed.1, key: key, collection: failed.2, outcome: "completed-failed")
  #expect(suiteVerdict(root: failed.0.path, ref: failed.1, key: key, collection: failed.2) == .missed)

  let failedEarly = try securityFixture()
  try writeSecurityCapture(
    root: failedEarly.0, ref: failedEarly.1, key: key, collection: failedEarly.2,
    outcome: "failed-incomplete")
  #expect(
    suiteVerdict(root: failedEarly.0.path, ref: failedEarly.1, key: key, collection: failedEarly.2)
      == .missed)

  let incomplete = try securityFixture()
  try writeSecurityCapture(
    root: incomplete.0, ref: incomplete.1, key: key, collection: incomplete.2, outcome: "incomplete")
  #expect(
    suiteVerdict(root: incomplete.0.path, ref: incomplete.1, key: key, collection: incomplete.2)
      == .missing)

  let duplicate = try securityFixture()
  try writeSecurityCapture(
    root: duplicate.0, ref: duplicate.1, key: key, collection: duplicate.2,
    extraRow: "security-behavior\tcapability-only\tcompleted-passed")
  #expect(
    suiteVerdict(root: duplicate.0.path, ref: duplicate.1, key: key, collection: duplicate.2)
      == .missing)
}

@Test func securityDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tsecurity-definitions\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  let key = "security.capability-only"
  #expect(
    text.contains(
      "coverage\t" + key
        + "\ttarwin-security-health\tv1\tsecurity-behavior:completed-passed\n"))
  #expect(text.contains("security-behavior\tcapability-only\trequired\n"))
  #expect(Set(securityBehaviorNames.keys).isSubset(of: Set(cases())))
}
