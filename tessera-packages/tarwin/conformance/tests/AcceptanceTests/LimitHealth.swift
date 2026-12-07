import Foundation
import Testing

@testable import Acceptance

func makeLimitCapture(
  root: URL, ref: Reference, key: String, collection: UUID, result: String = "pass",
  collectionField: String? = nil, boundary: String? = nil, beyond: String? = nil,
  lower: String = "64", upper: String = "65536", below: String = "63",
  above: String = "65537", nonPower: String = "96", cleanup: String = "complete",
  partial: String = "none", overrideState: String? = nil,
  machineProcessors: String = "2", concurrentActors: String = "2",
  concurrentUse: String = "exercised",
  concurrentOvercommit: String = "none", concurrentCleanup: String = "complete",
  terminator: Bool = true, rawOutput: Bool = true
) throws {
  let requirement = try #require(limitRequirements.first { $0.key == key })
  let needsOverride =
    key == "limits.threads-policy" || key == "limits.handles-policy"
    || key == "limits.queue-option"
  var lines = [
    "tarwin-limit-health\tv3\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "rule\t" + requirement.rule,
    "unit\t" + requirement.unit,
  ]
  if requirement.rule == "maximum" {
    let first = requirement.first
    lines.append("boundary-accepted\t" + (boundary ?? first))
    lines.append("beyond-rejected\t" + (beyond ?? String(UInt64(first)! + 1)))
  } else {
    lines += [
      "lower-boundary-accepted\t" + lower,
      "upper-boundary-accepted\t" + upper,
      "below-range-rejected\t" + below,
      "above-range-rejected\t" + above,
      "non-power-rejected\t" + nonPower,
    ]
  }
  lines += [
    "override\t" + (overrideState ?? (needsOverride ? "exercised" : "not-applicable")),
    "cleanup\t" + cleanup,
    "partial-success\t" + partial,
    "machine-processors\t" + machineProcessors,
    "concurrent-actors\t" + concurrentActors,
    "concurrent-use\t" + concurrentUse,
    "concurrent-overcommit\t" + concurrentOvercommit,
    "concurrent-cleanup\t" + concurrentCleanup,
  ]
  if terminator { lines.append("end\ttarwin-limit-health") }
  if rawOutput { lines.append("raw target counter output follows") }

  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let row = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1", result,
  ].joined(separator: "\t")
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
  if ref.target == .qemuSuite,
    FileManager.default.fileExists(
      atPath: root.appendingPathComponent(ref.serial).appendingPathComponent("qemu/execution.tsv").path)
  {
    try writeQemuExecutionEvidence(root: root, ref: ref, collection: collection)
  }
}

private func limitFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt\ttrain\tyes\tno\tvmx"))
  let id = UUID()
  try writeQemuExecutionEvidence(root: root, ref: ref, collection: id)
  return (root, ref, id)
}

@Test func maximumLimitPassRequiresExactBoundaryCleanupAndOverrideEvidence() throws {
  let (root, ref, id) = try limitFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try makeLimitCapture(root: root, ref: ref, key: "limits.channel-handles", collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "limits.channel-handles", collection: id) == .passed)

  try makeLimitCapture(root: root, ref: ref, key: "limits.queue-option", collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: "limits.queue-option", collection: id) == .passed)
}

@Test func maximumLimitRejectsWrongBoundaryCleanupPartialSuccessAndOverride() throws {
  let (root, ref, id) = try limitFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "limits.channel-handles"
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, boundary: "63")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, beyond: "64")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, cleanup: "incomplete")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, partial: "present")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(
    root: root, ref: ref, key: "limits.handles-policy", collection: id,
    overrideState: "not-applicable")
  #expect(suiteVerdict(root: root.path, ref: ref, key: "limits.handles-policy", collection: id) == .missed)
}

@Test func limitPassRequiresConcurrentUseWithoutOvercommitOrLeak() throws {
  let (root, ref, id) = try limitFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "limits.timers"
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)

  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, concurrentActors: "1")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, machineProcessors: "1")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, machineProcessors: "4097")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(
    root: root, ref: ref, key: key, collection: id, machineProcessors: "4",
    concurrentActors: "2")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, concurrentUse: "not-exercised")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, concurrentOvercommit: "present")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, concurrentCleanup: "incomplete")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, concurrentActors: "many")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
}

@Test func physicalLimitConcurrencyUsesTheReferenceISAMachinePopulation() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\tx64\tboard\ttarwin-build\tlinux-build\tno\tno\tno\tvmx"))
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  let key = "limits.timers"

  // The feature artifact fixture seals eight logical processors. A limit run
  // claiming all eight ran together is the complete concurrent measurement;
  // claiming a narrower machine contradicts the reference evidence even when
  // the limit count itself is exact.
  try makeLimitCapture(
    root: root, ref: ref, key: key, collection: collection,
    machineProcessors: "8", concurrentActors: "8")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)

  try makeLimitCapture(
    root: root, ref: ref, key: key, collection: collection,
    machineProcessors: "7", concurrentActors: "7")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .missed)

  let artifact = root.appendingPathComponent("board/reference/reference-isa-features.tsv")
  let exactISA = try String(contentsOf: artifact, encoding: .utf8)
  try FileManager.default.removeItem(at: artifact)
  try makeLimitCapture(
    root: root, ref: ref, key: key, collection: collection,
    machineProcessors: "8", concurrentActors: "8")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .missing)
  try exactISA.write(to: artifact, atomically: true, encoding: .utf8)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
}

@Test func ringRangePassRequiresBothEndsRejectionOutsideAndANonPower() throws {
  let (root, ref, id) = try limitFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "limits.ring-range-and-power-of-two"
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, nonPower: "64")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, upper: "65535")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}

@Test func proseOrWrongCollectionCannotSatisfyLimitEvidence() throws {
  let (root, ref, id) = try limitFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "limits.port-packets"
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, terminator: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, rawOutput: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeLimitCapture(
    root: root, ref: ref, key: key, collection: id, collectionField: UUID().uuidString)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  let text = try String(contentsOf: log, encoding: .utf8)
  try Data(text.replacingOccurrences(
    of: "end\ttarwin-limit-health\n", with: "end\ttarwin-limit-health-suffix\n").utf8)
    .write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id, result: "fail")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}

@Test func reorderedLimitHealthFieldsAreMalformedEvidence() throws {
  let (root, ref, id) = try limitFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "limits.channel-handles"
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  var lines = try String(contentsOf: log, encoding: .utf8).components(separatedBy: "\n")
  // The sealed field list is positional: moving a numeric observation after
  // the override row is not an equivalent encoding even though every field is
  // still present exactly once.
  lines.swapAt(7, 9)
  try Data(lines.joined(separator: "\n").utf8).write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
}

@Test func qemuLimitPopulationIsCrossBoundToTheSealedMachineWidth() throws {
  let (root, ref, id) = try limitFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "limits.channel-handles"
  try makeLimitCapture(root: root, ref: ref, key: key, collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)
  try writeQemuExecutionEvidence(root: root, ref: ref, collection: id, machineProcessors: 3)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}
