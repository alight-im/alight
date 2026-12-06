import Foundation
import Testing

@testable import Acceptance

private func performanceFixture(
  key: String = "metadata.lookup"
) throws -> (URL, Reference, Budget, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tno\tno"))
  let budget = try #require(budgets(false).first { $0.name == key })
  let collection = UUID()
  return (root, ref, budget, collection)
}

private func writeSeries(
  root: URL, ref: Reference, budget: Budget, collection: UUID,
  tarwin: Int, comparator: Int, workload: String = "reference-workload",
  independent: String = "yes", raw: String = "complete"
) throws {
  let systems =
    budget.baseline == "best-fs"
    ? ["linux-ext4", "linux-btrfs"]
    : budget.baseline == "absolute" ? [] : [budget.baseline]
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial,
      value: tarwin, collection: collection, workload: workload,
      independent: independent, raw: raw)
    for system in systems {
      try writePerformanceCapture(
        root: root, ref: ref, budget: budget, system: system, trial: trial,
        value: comparator, collection: collection, workload: workload,
        independent: independent, raw: raw)
    }
  }
}

@Test func performanceBudgetRequiresCompleteMethodEvidence() throws {
  let (root, ref, budget, collection) = try performanceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(root: root, ref: ref, budget: budget, collection: collection, tarwin: 96, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  let log = root.appendingPathComponent("board/metadata.lookup/tarwin-4.log")
  let original = try Data(contentsOf: log)
  try Data(" prose without a machine-readable method prefix".utf8).write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
  try original.write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
}

@Test func performanceMethodViolationsFailRatherThanPassAsNumbers() throws {
  let (root, ref, budget, collection) = try performanceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: 96,
    comparator: 100, independent: "no")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func performanceSeriesMustKeepWorkloadAndConfigurationFixed() throws {
  let (root, ref, budget, collection) = try performanceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(root: root, ref: ref, budget: budget, collection: collection, tarwin: 96, comparator: 100)
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "linux-ext4", trial: 3, value: 100,
    collection: collection, configuration: String(repeating: "c", count: 64))
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func interactivePerformanceEvidenceRequiresTheSealedPercentileStatistic() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "interactive.wake-p99-us")
  defer { try? FileManager.default.removeItem(at: root) }
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
      collection: collection, statistic: "measurement")
  }
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
      collection: collection)
  }
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
}

@Test func compilerBoundPerformanceEvidenceRequiresOneToolchainAcrossSystems() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "spec2017.rate")
  defer { try? FileManager.default.removeItem(at: root) }
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 99,
      collection: collection)
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "linux", trial: trial, value: 100,
      collection: collection)
  }
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "linux", trial: 2, value: 100,
    collection: collection, compiler: "other-compiler")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "linux", trial: 2, value: 100,
    collection: collection, compiler: "-")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func physicalDefinitionsSealPerformanceMethodVocabulary() throws {
  let ref = try #require(reference("physical\taarch64\tboard\tt\tl\tyes\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("performance-evidence\t") }
  #expect(rows.count == budgets(true).count)
  let interactive = try #require(rows.first { $0.contains("interactive.wake-p99-us") })
  #expect(interactive.contains("p99-under-load"))
  let spec = try #require(rows.first { $0.contains("spec2017.rate") })
  #expect(spec.contains("compiler-bound"))
}
