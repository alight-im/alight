import Foundation
import Testing

@testable import Acceptance

private func exactFixture(key: String) throws -> (URL, Reference, Budget, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tno\tno\tvmx"))
  let budget = try #require(budgets(false).first { $0.name == key })
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  return (root, ref, budget, collection)
}

private func writeExactSeries(
  root: URL, ref: Reference, budget: Budget, collection: UUID, tarwin: String,
  comparator: String = "0.20"
) throws {
  let systems =
    budget.baseline == "best-fs"
    ? ["linux-ext4", "linux-btrfs"]
    : budget.baseline == "absolute" ? [] : [budget.baseline]
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial,
      value: tarwin, collection: collection)
    for system in systems {
      try writePerformanceCapture(
        root: root, ref: ref, budget: budget, system: system, trial: trial,
        value: comparator, collection: collection)
    }
  }
}

@Test func positionalMeasurementsCompareWithoutBinaryRounding() throws {
  func value(_ text: String) throws -> ExactDecimalMeasurement {
    try #require(exactPositiveMeasurement(text))
  }
  #expect(ExactDecimalMeasurement.compare(try value("12"), try value("11.9")) == .greater)
  #expect(ExactDecimalMeasurement.compare(try value("12.0"), try value("12")) == .equal)
  #expect(ExactDecimalMeasurement.compare(try value("0.0000001"), try value("0.00000001")) == .greater)
  #expect(ExactDecimalMeasurement.compare(try value("0.00000001"), try value("0.0000001")) == .less)
  #expect(ExactDecimalMeasurement.compare(try value(".5"), try value("0.5")) == .equal)
  #expect(ExactDecimalMeasurement.compare(try value("5."), try value("5")) == .equal)
  for malformed in ["", ".", "0", "0.0", "-1", "+1", " 1", "1 ", "1e2", "1..0", "nan", "inf"] {
    #expect(exactPositiveMeasurement(malformed) == nil)
  }
}

@Test func throughputBoundaryUsesExactRatio() throws {
  let (root, ref, budget, collection) = try exactFixture(key: "metadata.lookup")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeExactSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: "0.19")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // Every other trial is exactly on the 95% boundary. This trial is beneath
  // it only after the eighteenth fractional digit; binary floating point
  // cannot represent that difference, but an exact geometric-mean comparison
  // must still reject the series.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 1,
    value: "0.189999999999999999", collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}


@Test func nonuniformSeriesCanMeetAnExactGeometricBoundary() throws {
  let (root, ref, budget, collection) = try exactFixture(key: "metadata.lookup")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeExactSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: "0.19")
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial,
      value: trial % 2 == 0 ? "0.38" : "0.095", collection: collection)
  }
  // The pairwise product is exactly 0.19^2, so the ten-run geometric mean is
  // exactly the 95% gate rather than merely close to it in binary arithmetic.
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2,
    value: "0.379999999999999999", collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func absoluteLatencyBoundaryUsesExactTenthPowerComparison() throws {
  let (root, ref, budget, collection) = try exactFixture(key: "interactive.wake-p99-us")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeExactSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: "50")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 1,
    value: "50.0000000000000000000001", collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 1,
    value: "49.9999999999999999999999", collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
}

@Test func exactEvidenceSurvivesValuesBeyondDoubleRange() throws {
  let (root, ref, budget, collection) = try exactFixture(key: "fault.anon")
  defer { try? FileManager.default.removeItem(at: root) }
  let huge = String(repeating: "1234567890", count: 59) + "12345678901"
  try writeExactSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: huge,
    comparator: huge)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  let tiny =
    "0." + String(repeating: "0", count: 400)
      + String(repeating: "1234567890", count: 29) + "12345678901"
  try writeExactSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: tiny,
    comparator: tiny)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 1,
    value: "1e2", collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
}
