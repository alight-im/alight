import Foundation
import Testing

@testable import Acceptance

func makeFuzzCapture(
  root: URL, ref: Reference, key: String, collection: UUID, result: String = "pass",
  collectionField: String? = nil, active: String = "true", coverage: String = "1200",
  corpus: String = "44", executions: String = "1000000", counterexamples: String = "0",
  failures: String = "none", mutations: [(String, String)]? = nil, terminator: Bool = true
) throws {
  let requirement = try #require(fuzzRequirements.first { $0.key == key })
  let dimensions = requirement.mutations.components(separatedBy: ",")
  let mutationRows = (mutations ?? dimensions.map { ($0, "enabled") }).map {
    "mutation\t\($0.0)\t\($0.1)"
  }
  var lines = [
    "tarwin-fuzz-health\tv1\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "run\tfuzzer-run-7",
    "method\tcoverage-guided",
    "surface\t" + requirement.surface,
    "inputs\tvalid-and-invalid",
  ]
  lines += mutationRows
  lines += [
    "coverage-edges\t" + coverage,
    "corpus-entries\t" + corpus,
    "executions\t" + executions,
    "counterexamples\t" + counterexamples,
    "failures\t" + failures,
    "active\t" + active,
  ]
  if terminator { lines.append("end\ttarwin-fuzz-health") }
  lines.append("raw fuzzer transcript follows")

  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let row = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1", result,
  ].joined(separator: "\t")
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
}

private func fuzzFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\trv64\tvirt\ttrain\tyes\tno"))
  return (root, ref, UUID())
}

@Test func continuousFuzzPassRequiresCurrentExactHealthEvidence() throws {
  let (root, ref, id) = try fuzzFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try makeFuzzCapture(root: root, ref: ref, key: "syscall.continuous-fuzz", collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "syscall.continuous-fuzz", collection: id) == .passed)
}

@Test func continuousFuzzRejectsWrongCollectionBuildAndMissingMutationEvidence() throws {
  let (root, ref, id) = try fuzzFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "syscall.continuous-fuzz"
  try makeFuzzCapture(root: root, ref: ref, key: key, collection: id, collectionField: UUID().uuidString)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  try makeFuzzCapture(root: root, ref: ref, key: key, collection: id, mutations: [
    ("call-numbers", "enabled"), ("argument-registers", "enabled"), ("argument-blocks", "enabled"),
  ])
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
}

@Test func continuousFuzzExplicitUnhealthIsAFailureNotAPass() throws {
  let (root, ref, id) = try fuzzFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "ring.continuous-fuzz"
  for (field, value) in [
    ("active", "false"), ("counterexamples", "1"), ("failures", "panic"),
  ] {
    try makeFuzzCapture(
      root: root, ref: ref, key: key, collection: id,
      active: field == "active" ? value : "true",
      counterexamples: field == "counterexamples" ? value : "0",
      failures: field == "failures" ? value : "none")
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  }
  try makeFuzzCapture(
    root: root, ref: ref, key: key, collection: id,
    mutations: [
      ("ring-geometries", "enabled"), ("cursors", "disabled"),
      ("operation-records", "enabled"), ("completion-capacity", "enabled"),
    ])
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}

@Test func proseOrFailRowsCannotSatisfyContinuousFuzzing() throws {
  let (root, ref, id) = try fuzzFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "syscall.continuous-fuzz"
  try makeFuzzCapture(root: root, ref: ref, key: key, collection: id, terminator: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeFuzzCapture(root: root, ref: ref, key: key, collection: id)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  let text = try String(contentsOf: log, encoding: .utf8)
  try Data(text.replacingOccurrences(
    of: "end\ttarwin-fuzz-health\n", with: "end\ttarwin-fuzz-health-suffix\n").utf8)
    .write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeFuzzCapture(root: root, ref: ref, key: key, collection: id, result: "fail")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}

@Test func continuousFuzzMalformedFailureAndMutationPopulationsAreNotVerified() throws {
  let (root, ref, id) = try fuzzFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "syscall.continuous-fuzz"

  // Punctuation is not the empty failure list: only the exact token `none`
  // may represent no failures.
  for failures in [",,", "panic,", "not-in-the-vocabulary", "panic,panic"] {
    try makeFuzzCapture(root: root, ref: ref, key: key, collection: id, failures: failures)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  }

  // The mutation rows must be exactly the sealed population: neither extra
  // nor unknown dimensions can change the contract the archive claims.
  let required = try #require(fuzzRequirements.first { $0.key == key }).mutations
    .components(separatedBy: ",")
  try makeFuzzCapture(
    root: root, ref: ref, key: key, collection: id,
    mutations: required.map { ($0, "enabled") } + [("extra-dimension", "enabled")])
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeFuzzCapture(
    root: root, ref: ref, key: key, collection: id,
    mutations: [("unknown-dimension", "enabled")] + required.dropFirst().map { ($0, "enabled") })
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
}
