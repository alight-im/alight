import Foundation
import Testing

@testable import Acceptance

private let preemptionKey = "sched.preemption-critical-section"

func makeTraceBoundCapture(
  root: URL, ref: Reference, collection: UUID, result: String = "pass",
  collectionField: String? = nil, measurement: String = "preemption-disabled-critical-section-maximum",
  unit: String = "microseconds", bound: String = "20", samples: String = "4096",
  worst: String = "20", violations: String = "0", terminator: Bool = true,
  extraField: Bool = false
) throws {
  var lines = [
    "tarwin-trace-bound-health\tv1\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + preemptionKey,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "measurement\t" + measurement,
    "unit\t" + unit,
    "bound\t" + bound,
    "samples\t" + samples,
    "worst\t" + worst,
    "violations\t" + violations,
  ]
  if extraField { lines.append("unexpected\ttrue") }
  if terminator { lines.append("end\ttarwin-trace-bound-health") }
  lines.append("raw scheduler trace follows")
  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(preemptionKey)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let row = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, preemptionKey, "tarwin", ref.tarwin,
    "1", result,
  ].joined(separator: "\t")
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
}

private func traceBoundFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(reference("physical\tx64\tboard\ttrain\tlinux\tno\tno\tno\tvmx"))
  return (root, ref, UUID())
}

private func preemptionVerdict(root: URL, ref: Reference, collection: UUID) -> Verdict {
  suiteVerdict(root: root.path, ref: ref, key: preemptionKey, collection: collection)
}

@Test func preemptionTraceAcceptsExactlyTwentyMicrosecondsWithoutViolations() throws {
  let (root, ref, id) = try traceBoundFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try makeTraceBoundCapture(root: root, ref: ref, collection: id)
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .passed)
}

@Test func preemptionTraceOverBoundOrViolationIsAFailNotAnAverage() throws {
  let (root, ref, id) = try traceBoundFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  for (worst, violations) in [("20.001", "0"), ("19", "1")] {
    try makeTraceBoundCapture(
      root: root, ref: ref, collection: id, worst: worst, violations: violations)
    #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missed)
  }
}

@Test func preemptionTraceEvidenceMustBindCollectionMeasurementAndTerminatorExactly() throws {
  let (root, ref, id) = try traceBoundFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, collectionField: UUID().uuidString)
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missing)
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, measurement: "critical-section")
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missing)
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, unit: "nanoseconds")
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missing)
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, bound: "20.0")
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missing)
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, terminator: false)
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missing)
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, extraField: true)
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missing)
}

@Test func preemptionTraceResultFailureCannotBeReinterpretedAsPass() throws {
  let (root, ref, id) = try traceBoundFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, result: "fail")
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missed)
  try makeTraceBoundCapture(root: root, ref: ref, collection: id, result: "measured")
  #expect(preemptionVerdict(root: root, ref: ref, collection: id) == .missing)
}
