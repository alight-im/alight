import Foundation
import Testing

@testable import Acceptance

private func loaderFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\trv64\tloader-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

private func writeLoaderCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  outcome: String = "completed-passed", result: String = "pass", omitRow: Bool = false
) throws {
  let behavior = try #require(loaderBehaviorNames[key])
  var lines = [
    "tarwin-loader-health\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
  ]
  if !omitRow { lines.append("loader-behavior\t" + behavior + "\t" + outcome) }
  lines.append("end\ttarwin-loader-health")
  lines.append("raw loader observations follow")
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

@Test func loaderBehaviorHealthUsesTheSealedCompletionOutcomeForEveryCase() throws {
  for key in loaderBehaviorNames.keys {
    let (root, ref, collection) = try loaderFixture()
    try writeLoaderCapture(root: root, ref: ref, key: key, collection: collection)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
  }

  let failed = try loaderFixture()
  try writeLoaderCapture(
    root: failed.0, ref: failed.1, key: "loader.image-integrity", collection: failed.2,
    outcome: "completed-failed")
  #expect(
    suiteVerdict(
      root: failed.0.path, ref: failed.1, key: "loader.image-integrity", collection: failed.2)
      == .missed)

  let failedEarly = try loaderFixture()
  try writeLoaderCapture(
    root: failedEarly.0, ref: failedEarly.1, key: "loader.page-integrity", collection: failedEarly.2,
    outcome: "failed-incomplete")
  #expect(
    suiteVerdict(
      root: failedEarly.0.path, ref: failedEarly.1, key: "loader.page-integrity",
      collection: failedEarly.2) == .missed)

  let incomplete = try loaderFixture()
  try writeLoaderCapture(
    root: incomplete.0, ref: incomplete.1, key: "loader.trust-state", collection: incomplete.2,
    outcome: "incomplete")
  #expect(
    suiteVerdict(
      root: incomplete.0.path, ref: incomplete.1, key: "loader.trust-state", collection: incomplete.2)
      == .missing)

  let missingRow = try loaderFixture()
  try writeLoaderCapture(
    root: missingRow.0, ref: missingRow.1, key: "loader.train-target", collection: missingRow.2,
    omitRow: true)
  #expect(
    suiteVerdict(
      root: missingRow.0.path, ref: missingRow.1, key: "loader.train-target",
      collection: missingRow.2) == .missing)
}

@Test func loaderBehaviorDefinitionsSealTheBehaviorPopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\tx64\tloader-definitions\ttrain\tno\tno\tvmx"))
  let text = requiredDefinitions(ref, run: UUID())
  for (key, behavior) in loaderBehaviorNames {
    #expect(
      text.contains(
        "coverage\t" + key + "\ttarwin-loader-health\tv1\tloader-behavior:completed-passed\n"))
    #expect(text.contains("loader-behavior\t" + behavior + "\trequired\n"))
  }
  #expect(Set(loaderBehaviorNames.keys).count == 5)
  #expect(Set(loaderBehaviorNames.values).count == 5)
}
