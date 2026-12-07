import Foundation
import Testing

@testable import Acceptance

func makePowerCapture(
  root: URL, ref: Reference, collection: UUID, result: String = "pass",
  collectionField: String? = nil, successful: String = "10000", failed: String = "0",
  terminator: Bool = true, rawSuffix: Bool = true
) throws {
  let key = "power.10000-cycles"
  var lines = [
    "tarwin-power-cycles\tv1\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "successful-cycles\t" + successful,
    "failed-cycles\t" + failed,
  ]
  if terminator { lines.append("end\ttarwin-power-cycles") }
  lines.append(rawSuffix ? "raw power transcript follows" : "")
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

private func powerFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(reference("physical\tx64\tboard\ttrain\tlinux\tno\tno\tno\tvmx"))
  return (root, ref, UUID())
}

@Test func powerCyclePassRequiresAtLeastTenThousandSuccessfulCycles() throws {
  let (root, ref, id) = try powerFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try makePowerCapture(root: root, ref: ref, collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "power.10000-cycles", collection: id) == .passed)
  try makePowerCapture(root: root, ref: ref, collection: id, successful: "10001")
  #expect(suiteVerdict(root: root.path, ref: ref, key: "power.10000-cycles", collection: id) == .passed)
}

@Test func powerCycleCounterShortfallOrFailureIsAFail() throws {
  let (root, ref, id) = try powerFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  for (successful, failed) in [("9999", "0"), ("10000", "1")] {
    try makePowerCapture(root: root, ref: ref, collection: id, successful: successful, failed: failed)
    #expect(suiteVerdict(root: root.path, ref: ref, key: "power.10000-cycles", collection: id) == .missed)
  }
}

@Test func powerCycleEvidenceMustBindTheCurrentCollectionExactly() throws {
  let (root, ref, id) = try powerFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try makePowerCapture(root: root, ref: ref, collection: id, collectionField: UUID().uuidString)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "power.10000-cycles", collection: id) == .missing)
  try makePowerCapture(root: root, ref: ref, collection: id, terminator: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "power.10000-cycles", collection: id) == .missing)
  try makePowerCapture(root: root, ref: ref, collection: id, rawSuffix: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "power.10000-cycles", collection: id) == .missing)
  let key = "power.10000-cycles"
  try makePowerCapture(root: root, ref: ref, collection: id)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  let text = try String(contentsOf: log, encoding: .utf8)
  try Data(text.replacingOccurrences(
    of: "end\ttarwin-power-cycles\n", with: "end\ttarwin-power-cycles-suffix\n").utf8)
    .write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  // Raw target output is opaque audit bytes, not UTF-8 evidence syntax.
  try makePowerCapture(root: root, ref: ref, collection: id)
  var opaque = try Data(contentsOf: log)
  opaque.append(contentsOf: [0xff, 0x00, 0x0a])
  try opaque.write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)

  try makePowerCapture(root: root, ref: ref, collection: id, result: "fail")
  #expect(suiteVerdict(root: root.path, ref: ref, key: "power.10000-cycles", collection: id) == .missed)
}
