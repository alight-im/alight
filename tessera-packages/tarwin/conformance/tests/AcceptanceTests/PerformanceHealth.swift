import Foundation
import Testing

@testable import Acceptance

private func performanceFixture(
  key: String = "metadata.lookup"
) throws -> (URL, Reference, Budget, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tno\tno\tvmx"))
  let budget = try #require(budgets(false).first { $0.name == key })
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  return (root, ref, budget, collection)
}

private func writeSeries(
  root: URL, ref: Reference, budget: Budget, collection: UUID,
  tarwin: Int, comparator: Int, workload: String? = nil,
  independent: String = "yes", raw: String = "complete", samples: UInt64 = 128
) throws {
  let systems =
    budget.baseline == "best-fs"
    ? ["linux-ext4", "linux-btrfs"]
    : budget.baseline == "absolute" ? [] : [budget.baseline]
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial,
      value: tarwin, collection: collection, workload: workload,
      independent: independent, raw: raw, samples: samples)
    for system in systems {
      try writePerformanceCapture(
        root: root, ref: ref, budget: budget, system: system, trial: trial,
        value: comparator, collection: collection, workload: workload,
        independent: independent, raw: raw, samples: samples)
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

@Test func trivialProbeEvidenceRequiresTheSealedInterleavedHitStatistic() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "probe.trivial-ns")
  defer { try? FileManager.default.removeItem(at: root) }

  // A mean or otherwise generic measurement is a different experiment even
  // when its number is below 50 ns: the target case's method is the difference
  // between the best armed round and best unarmed-control round across seven
  // interleaved repetitions of 4,096 hook hits.
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
      collection: collection, statistic: "measurement",
      samples: probeTrivialOverheadMinimumSamples,
      measurementCores: probeTrivialOverheadMeasurementCores)
  }
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
      collection: collection, samples: probeTrivialOverheadMinimumSamples,
      measurementCores: probeTrivialOverheadMeasurementCores)
  }
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // Dropping even one repetition observation means the row cannot claim
  // the sealed repetition shape. This is positive method failure rather than missing
  // archive structure because the malformed fact is inside a complete row.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples - 1,
    measurementCores: probeTrivialOverheadMeasurementCores)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // Hook-hit overhead is per-CPU. A machine-wide or normalized multi-core
  // experiment cannot be the ≤50-ns-per-hit measurement even with the right
  // statistic and sample population.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores + 1)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // The sample-count field is not the evidence: the raw capture itself must
  // carry both round totals of every one of the seven repetitions. Restore a
  // valid capture, remove one raw repetition row, and the same numeric
  // result becomes a method failure.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // Interleaving is not a prose annotation. Without the clock start row of
  // even one armed repetition the controller cannot replay the alternating
  // fourteen-round sequence, so the capture is method failure even though
  // every total and best row still balances.
  let interleavingLog = root.appendingPathComponent("board/probe.trivial-ns/tarwin-4.log")
  var interleavingLines = try String(contentsOf: interleavingLog, encoding: .utf8)
    .components(separatedBy: "\n")
  interleavingLines.removeAll { $0.hasPrefix("armed-repetition-3-start-nanoseconds ") }
  try Data(interleavingLines.joined(separator: "\n").utf8).write(to: interleavingLog)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // A clock interval that no longer subtracts to its round total is
  // contradictory raw evidence. Restore a valid capture and remove exactly
  // one nanosecond from the first unarmed interval without touching totals.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  interleavingLines = try String(contentsOf: interleavingLog, encoding: .utf8)
    .components(separatedBy: "\n")
  if let end = interleavingLines.firstIndex(where: {
    $0.hasPrefix("unarmed-repetition-1-end-nanoseconds ")
  }) {
    let row = interleavingLines[end].components(separatedBy: " ")
    if let value = UInt64(row.last ?? "") {
      interleavingLines[end] = "unarmed-repetition-1-end-nanoseconds \(value - 1)"
    }
  }
  try Data(interleavingLines.joined(separator: "\n").utf8).write(to: interleavingLog)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // The scored measurement is the exact quotient of the raw nanosecond
  // difference, not its floored integer diagnostic: one additional nanosecond
  // spread over 4,096 hits has a finite positional decimal form and passes
  // the same ceiling without being rounded down to 40.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4,
    value: "40.000244140625", collection: collection,
    samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores,
    probeDifferenceAdjustment: 1)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // The floored 40 ns diagnostic beside that same raw difference is not the
  // measurement: rounding it down would let a value above 40 masquerade as
  // exactly 40, so the row is method failure.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores,
    probeDifferenceAdjustment: 1)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  let log = root.appendingPathComponent("board/probe.trivial-ns/tarwin-4.log")
  var captureLines = try String(contentsOf: log, encoding: .utf8).components(separatedBy: "\n")
  captureLines.removeAll { $0.hasPrefix("armed-repetition-7-total-nanoseconds ") }
  try Data(captureLines.joined(separator: "\n").utf8).write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // A zero round total is clock-inconclusive rather than a valid measurement
  // of a 4,096-hit round.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  captureLines = try String(contentsOf: log, encoding: .utf8).components(separatedBy: "\n")
  if let first = captureLines.firstIndex(where: {
    $0.hasPrefix("unarmed-repetition-1-total-nanoseconds ")
  }) {
    captureLines[first] = "unarmed-repetition-1-total-nanoseconds 0"
  }
  try Data(captureLines.joined(separator: "\n").utf8).write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // A copied or inconsistent best row likewise cannot stand for the seven
  // repetitions: the reported best totals are machine-checked as the minima
  // of the raw repetition population.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  captureLines = try String(contentsOf: log, encoding: .utf8).components(separatedBy: "\n")
  if let best = captureLines.firstIndex(where: { $0.hasPrefix("armed-total-nanoseconds ") }) {
    captureLines[best] = "armed-total-nanoseconds 1"
  }
  try Data(captureLines.joined(separator: "\n").utf8).write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // Finally the scored positional decimal row is cross-bound to the raw
  // target figure. A lower scored number beside authentic 40 ns target
  // evidence is a method failure rather than a passing substitution.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  let measurement = root.appendingPathComponent("board/probe.trivial-ns/tarwin-4.tsv")
  let row = try String(contentsOf: measurement, encoding: .utf8)
  try Data(
    row.replacingOccurrences(of: "\t40\tnanoseconds", with: "\t39\tnanoseconds").utf8
  ).write(to: measurement)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func trivialProbeEvidenceRequiresTheExactExperimentShape() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "probe.trivial-ns")
  defer { try? FileManager.default.removeItem(at: root) }
  func writeValidSeries() throws {
    for trial in 1...10 {
      try writePerformanceCapture(
        root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
        collection: collection, samples: probeTrivialOverheadMinimumSamples,
        measurementCores: probeTrivialOverheadMeasurementCores)
    }
  }
  try writeValidSeries()
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // Seven repetitions are the experiment, not a floor. A row claiming more
  // samples than the sealed shape contains is summarizing a different
  // statistic even when every raw figure row is individually consistent.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples + 1,
    measurementCores: probeTrivialOverheadMeasurementCores)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // An eighth repetition row in the raw capture is the same shape violation
  // observed from the target side: a fourteen-repetition or open-ended
  // experiment is not the sealed seven-repetition statistic, so the extra
  // rows are method failure rather than additional evidence.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  let log = root.appendingPathComponent("board/probe.trivial-ns/tarwin-4.log")
  var captureText = try String(contentsOf: log, encoding: .utf8)
  captureText += "\nunarmed-repetition-8-total-nanoseconds 4096000\n"
  try Data(captureText.utf8).write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
    collection: collection, samples: probeTrivialOverheadMinimumSamples,
    measurementCores: probeTrivialOverheadMeasurementCores)
  captureText = try String(contentsOf: log, encoding: .utf8)
  captureText += "\narmed-repetition-0-total-nanoseconds 4096000\n"
  try Data(captureText.utf8).write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // The same exact-population rule covers the timing rows. An indexed clock
  // row outside the sealed seven repetitions cannot be treated as harmless
  // prose because it is evidence of a different experiment shape.
  for foreignRow in [
    "unarmed-repetition-8-start-nanoseconds 1",
    "armed-repetition-0-end-nanoseconds 2",
  ] {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
      collection: collection, samples: probeTrivialOverheadMinimumSamples,
      measurementCores: probeTrivialOverheadMeasurementCores)
    captureText = try String(contentsOf: log, encoding: .utf8)
    captureText += "\n" + foreignRow + "\n"
    try Data(captureText.utf8).write(to: log)
    #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  }

  // Figure-shaped rows use exactly the machine row form. A valueless or
  // tab-delimited repetition/shape row cannot be overlooked as prose beside
  // an otherwise valid capture; it is malformed machine evidence.
  for malformedRow in [
    "rounds",
    "rounds\t4096",
    "unarmed-repetition-1-start-nanoseconds",
  ] {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 40,
      collection: collection, samples: probeTrivialOverheadMinimumSamples,
      measurementCores: probeTrivialOverheadMeasurementCores)
    captureText = try String(contentsOf: log, encoding: .utf8)
    captureText += "\n" + malformedRow + "\n"
    try Data(captureText.utf8).write(to: log)
    #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  }

  // The verified worst-case cost is the target's own evidence of which
  // signed probe image was measured. One collection measures one image, so
  // a trial reporting a different verified cost contradicts the series even
  // when every row is internally consistent and the measurement meets the
  // ceiling.
  try writeValidSeries()
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
  captureText = try String(contentsOf: log, encoding: .utf8)
  try Data(
    captureText.replacingOccurrences(
      of: "verified-worst-case-instructions 12",
      with: "verified-worst-case-instructions 13"
    ).utf8
  ).write(to: log)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func trivialProbeInterleavingIsSequenceEvidenceNotAProseClaim() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "probe.trivial-ns")
  defer { try? FileManager.default.removeItem(at: root) }
  func writeValidSeries() throws {
    for trial in 1...10 {
      try writePerformanceCapture(
        root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
        collection: collection, samples: probeTrivialOverheadMinimumSamples,
        measurementCores: probeTrivialOverheadMeasurementCores)
    }
  }
  try writeValidSeries()
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  let log = root.appendingPathComponent("board/probe.trivial-ns/tarwin-4.log")

  // Rebuilds the fourteen repetition clock rows of the trial-4 capture in a
  // chosen round order. Every repetition keeps the total the fixture
  // measured, so per-round subtraction, the best-row minima, the per-hit
  // floors and the overhead quotient all remain internally consistent: only
  // the sequence in which the rounds ran changes.
  func rewriteClockRows(order: [(String, UInt64)]) throws {
    let existing = try String(contentsOf: log, encoding: .utf8).components(separatedBy: "\n")
    var totals: [String: UInt64] = [:]
    for line in existing {
      let fields = line.components(separatedBy: " ")
      guard fields.count == 2, fields[0].hasSuffix("-total-nanoseconds"),
        fields[0].hasPrefix("unarmed-repetition-") || fields[0].hasPrefix("armed-repetition-"),
        let value = UInt64(fields[1])
      else { continue }
      totals[fields[0]] = value
    }
    var kept = existing.filter { line in
      let first = line.components(separatedBy: " ").first ?? ""
      return !first.hasPrefix("unarmed-repetition-") && !first.hasPrefix("armed-repetition-")
    }
    var clock: UInt64 = 1_000_000
    for (side, repetition) in order {
      let total = try #require(totals["\(side)-repetition-\(repetition)-total-nanoseconds"])
      let start = clock
      let end = start + total
      clock = end + 97
      kept.append("\(side)-repetition-\(repetition)-start-nanoseconds \(start)")
      kept.append("\(side)-repetition-\(repetition)-end-nanoseconds \(end)")
      kept.append("\(side)-repetition-\(repetition)-total-nanoseconds \(total)")
    }
    try Data(kept.joined(separator: "\n").utf8).write(to: log)
  }

  // A batch of every control round followed by every probe round satisfies
  // pairwise non-overlap while being a different experiment: interruption
  // effects no longer bind the paired rounds, so the controller rejects the
  // ordering even though every total, best and derived row still balances.
  let repetitions = 1...probeTrivialOverheadMinimumSamples
  let batched: [(String, UInt64)] = repetitions.map { ("unarmed", $0) }
    + repetitions.map { ("armed", $0) }
  try rewriteClockRows(order: batched)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // The reverse batch is the same shape violation read from the other side:
  // probe rounds completed before their controls are not interleaved either.
  let reverseBatched: [(String, UInt64)] = repetitions.map { ("armed", $0) }
    + repetitions.map { ("unarmed", $0) }
  try rewriteClockRows(order: reverseBatched)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // The chain alternation may start on either side: armed-first order is the
  // same interleaved experiment with the roles exchanged, so the capture is
  // valid evidence again.
  let armedFirst: [(String, UInt64)] = repetitions.flatMap { [("armed", $0), ("unarmed", $0)] }
  try rewriteClockRows(order: armedFirst)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // One inverted pair inside an otherwise alternating chain breaks the
  // sequence edge exactly where the inversion happened: the controller
  // replays all thirteen edges rather than checking only the end points.
  let invertedPair: [(String, UInt64)] = repetitions.flatMap { repetition -> [(String, UInt64)] in
    repetition == 4
      ? [("armed", repetition), ("unarmed", repetition)]
      : [("unarmed", repetition), ("armed", repetition)]
  }
  try rewriteClockRows(order: invertedPair)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // Restore the valid interleaved capture so the fixture leaves no mutated
  // evidence behind for a verdict that inspects the whole series.
  try writeValidSeries()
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

@Test func explicitlyNamedWorkloadsCannotBeSubstituted() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "fio.read4k.q1")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(root: root, ref: ref, budget: budget, collection: collection, tarwin: 96, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 96,
    collection: collection, workload: "a-faster-storage-test")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func performanceEvidenceCannotClaimCompleteRawEvidenceWithNoRawBytes() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "switch")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: 90, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(budget.name)
    .appendingPathComponent("tarwin-1.log")
  let text = try String(contentsOf: log, encoding: .utf8)
  try text.replacingOccurrences(of: "raw workload observations follow", with: "")
    .write(to: log, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
}

@Test func percentilePerformanceEvidenceRequiresAMeasurableSamplePopulation() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "interactive.wake-p99-us")
  defer { try? FileManager.default.removeItem(at: root) }
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
      collection: collection, samples: 99)
  }
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  for trial in 1...10 {
    try writePerformanceCapture(
      root: root, ref: ref, budget: budget, system: "tarwin", trial: trial, value: 40,
      collection: collection, samples: 100)
  }
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
}

@Test func performanceExecutionIdentityMustBePresentWellFormedAndV4() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "switch")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: 90, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection, execution: "execution with spaces")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(budget.name)
    .appendingPathComponent("tarwin-2.log")
  let text = try String(contentsOf: log, encoding: .utf8)
  try text.replacingOccurrences(
    of: "tarwin-performance-health\tv4", with: "tarwin-performance-health\tv3"
  ).write(to: log, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)

  let reordered = text.replacingOccurrences(
    of: "trial\t2\nexecution\texecution-tarwin-2",
    with: "execution\texecution-tarwin-2\ntrial\t2")
  try reordered.write(to: log, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
}

@Test func performanceTrialsCannotReuseOneExecutionIdentity() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "switch")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: 90, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection, execution: "execution-tarwin-1")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "linux", trial: 5, value: 100,
    collection: collection, execution: "execution-tarwin-1")
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func performanceCapturesMustMatchTheSealedMethodArtifacts() throws {
  let (root, ref, budget, collection) = try performanceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(root: root, ref: ref, budget: budget, collection: collection, tarwin: 96, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  let versions = root.appendingPathComponent("board/reference/workload-versions.tsv")
  let exactVersions = try String(contentsOf: versions, encoding: .utf8)
  try exactVersions.replacingOccurrences(
    of: "budget\tmetadata.lookup\treference-workload\t1.0",
    with: "budget\tmetadata.lookup\treference-workload\t1.1"
  ).write(to: versions, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try exactVersions.write(to: versions, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  let configurations = root.appendingPathComponent("board/reference/workload-configuration.tsv")
  let exactConfigurations = try String(contentsOf: configurations, encoding: .utf8)
  let originalPayload = "reference configuration for metadata.lookup"
  let changedPayload = "sealed but different configuration for metadata.lookup"
  try exactConfigurations.replacingOccurrences(
    of: "budget\tmetadata.lookup\t" + referenceTestDigest(originalPayload) + "\t"
      + referenceTestHex(originalPayload),
    with: "budget\tmetadata.lookup\t" + referenceTestDigest(changedPayload) + "\t"
      + referenceTestHex(changedPayload)
  ).write(to: configurations, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try exactConfigurations.write(to: configurations, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
}

@Test func malformedPerformanceMethodArtifactsAreMissingEvidence() throws {
  let (root, ref, budget, collection) = try performanceFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(root: root, ref: ref, budget: budget, collection: collection, tarwin: 96, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  let compilers = root.appendingPathComponent("board/reference/compiler-options.txt")
  let exact = try String(contentsOf: compilers, encoding: .utf8)
  try FileManager.default.removeItem(at: compilers)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
  try exact.write(to: compilers, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try exact.replacingOccurrences(
    of: "budget\tmetadata.lookup\t-\t-\t-\toptions-utf8-hex",
    with: "budget\tmetadata.lookup\treference-compiler\t-\t-\toptions-utf8-hex"
  ).write(to: compilers, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
}

@Test func performanceMachinePopulationIsBoundToReferenceISAEvidence() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "switch")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(root: root, ref: ref, budget: budget, collection: collection, tarwin: 90, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // A capture that names a different machine width contradicts the sealed
  // all-core reference-ISA inventory even when every other method fact is
  // internally consistent.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection, machineProcessors: 7)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // Recanonicalizing the ISA artifact around a four-processor machine is not
  // a way to weaken already archived captures: the population is cross-bound,
  // so the old eight-processor captures now contradict their own reference
  // evidence. A missing feature artifact is missing evidence instead.
  let artifact = root.appendingPathComponent("board/reference/reference-isa-features.tsv")
  let exactISA = try String(contentsOf: artifact, encoding: .utf8)
  try requiredReferenceISAFeatureEvidence(ref: ref, collection: collection, logicalCPUs: 4)
    .write(to: artifact, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try FileManager.default.removeItem(at: artifact)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
  try exactISA.write(to: artifact, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // The width is a bounded positive machine population, not an unvalidated
  // decimal field. Zero and a population beyond section 32 are method failure.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 3, value: 90,
    collection: collection, machineProcessors: 0)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 3, value: 90,
    collection: collection, machineProcessors: referenceMaximumLogicalCPUs + 1)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
}

@Test func performanceMeasurementCorePopulationIsBehavioralEvidence() throws {
  let (root, ref, budget, collection) = try performanceFixture(key: "switch")
  defer { try? FileManager.default.removeItem(at: root) }
  try writeSeries(
    root: root, ref: ref, budget: budget, collection: collection, tarwin: 90, comparator: 100)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // Zero cores and a measurement wider than the machine are positive method
  // contradictions, not missing archive structure.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection, measurementCores: 0)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection, measurementCores: 9)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // A width inside the machine is still a method failure when it changes
  // beneath the comparison: one trial measured a different experiment from
  // the other Tarwin and comparator rows even though every row is individually
  // plausible.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection, measurementCores: 4)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // Removing the measurement-width row makes the v4 envelope malformed: the
  // controller cannot know whether the measurement claims machine-wide,
  // normalized-per-core or deliberately narrowed execution.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2, value: 90,
    collection: collection)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(budget.name)
    .appendingPathComponent("tarwin-2.log")
  let exact = try String(contentsOf: log, encoding: .utf8)
  try exact.replacingOccurrences(
    of: "machine-processors\t8\nmeasurement-cores\t8\n",
    with: "machine-processors\t8\n"
  ).write(to: log, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
  try exact.write(to: log, atomically: true, encoding: .utf8)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
}

@Test func oneFlowLineRateEvidenceRequiresItsNetworkTopology() throws {
  let (root, ref, budget, collection) = try performanceFixture(
    key: performanceOneFlowLineRateKey)
  defer { try? FileManager.default.removeItem(at: root) }
  let lineRateValue = Int(performance100GbELineRateBitsPerSecond)
  try writeSeries(
    root: root, ref: ref, budget: budget, collection: collection,
    tarwin: lineRateValue, comparator: 0)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  // A wider experiment is not the one-flow target even when its throughput
  // number meets line rate. Restore the passing capture after every mutation
  // so each failure below is attributable to exactly one method fact.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2,
    value: lineRateValue, collection: collection, measurementCores: 5)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2,
    value: lineRateValue, collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)

  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2,
    value: lineRateValue, collection: collection, networkFlows: 2)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2,
    value: lineRateValue, collection: collection,
    networkLinkBitsPerSecond: 10_000_000_000)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missed)

  // A line-rate capture without the topology rows is malformed evidence
  // rather than a failed measurement: it is outside the sealed v4 vocabulary.
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2,
    value: lineRateValue, collection: collection, networkFields: false)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .missing)
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 2,
    value: lineRateValue, collection: collection)
  #expect(budgetVerdict(root.path, ref, budget, collection: collection) == .passed)
}

@Test func performanceScoringCoversTheCanonicalBudgetPopulationAtScale() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tyes\tno\tno\tvmx"))
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)

  // Exercise every budget, including battery rows, with a complete ten-trial
  // series for every required comparator. Equal comparative measurements pass
  // every ratio gate; absolute rows are evaluated in their own direction, so
  // the very large one-flow network floor correctly fails at a small fixture
  // value instead of being hidden by a special case. The scale of the loop is
  // the point: artifact parsing, health validation, series identity and
  // geometric means all compose across the canonical population.
  for budget in budgets(true) {
    try writeSeries(
      root: root, ref: ref, budget: budget, collection: collection,
      tarwin: 100, comparator: 100, samples: 1_000)
    let expected: Verdict
    if budget.baseline == "absolute" {
      let passes = budget.lower ? 100 <= budget.limit : 100 >= budget.limit
      expected = passes ? .passed : .missed
    } else {
      expected = .passed
    }
    #expect(budgetVerdict(root.path, ref, budget, collection: collection) == expected)
  }
}

@Test func physicalDefinitionsSealPerformanceMethodVocabulary() throws {
  let ref = try #require(reference("physical\taarch64\tboard\tt\tl\tyes\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("performance-evidence\t") }
  #expect(rows.count == budgets(true).count)
  #expect(rows.allSatisfy { $0.contains("tarwin-performance-health\tv4\t") })
  #expect(rows.allSatisfy { $0.contains("unique-execution-required") })
  #expect(rows.allSatisfy { $0.contains("machine-processors-cross-bound") })
  #expect(rows.allSatisfy { $0.contains("measurement-cores-required") })
  #expect(rows.allSatisfy { $0.contains("measurement-cores-consistent") })
  #expect(rows.allSatisfy { $0.contains("positive-positional-decimal") })
  #expect(rows.allSatisfy { $0.contains("geometric-mean-exact-tenth-power") })
  let interactive = try #require(rows.first { $0.contains("interactive.wake-p99-us") })
  #expect(interactive.contains("p99-under-load"))
  #expect(interactive.contains("minimum-samples-100"))
  let deadline = try #require(rows.first { $0.contains("deadline.release-p999-us") })
  #expect(deadline.contains("minimum-samples-1000"))
  let probe = try #require(rows.first { $0.contains("probe.trivial-ns") })
  #expect(probe.contains(probeTrivialOverheadStatistic))
  #expect(probe.contains("minimum-samples-" + String(probeTrivialOverheadMinimumSamples)))
  #expect(
    probe.contains(
      "exact-measurement-cores-" + String(probeTrivialOverheadMeasurementCores)))
  #expect(probe.contains(probeTrivialRawRepetitionTotalsRequired))
  #expect(probe.contains(probeTrivialExactSampleShapeRequired))
  #expect(probe.contains(probeTrivialVerifiedCostConsistent))
  #expect(probe.contains(probeTrivialInterleavingTimestampsRequired))
  #expect(probe.contains(probeTrivialRawFigureRowsExact))
  let spec = try #require(rows.first { $0.contains("spec2017.rate") })
  #expect(spec.contains("compiler-bound"))
  #expect(spec.contains("spec-cpu-2017"))
  let fio = try #require(rows.first { $0.contains("fio.read4k.q1") })
  #expect(fio.contains("\tfio\t"))
  let lineRate = try #require(rows.first { $0.contains(performanceOneFlowLineRateKey) })
  #expect(lineRate.contains("one-flow-line-rate"))
  #expect(lineRate.contains("network-flows-1"))
  #expect(lineRate.contains("network-link-bits-per-second-100000000000"))
  #expect(lineRate.contains("maximum-measurement-cores-4"))

  let budgetRows = text.components(separatedBy: "\n").filter { $0.hasPrefix("budget\t") }
  let lineRateBudget = try #require(budgetRows.first { $0.contains(performanceOneFlowLineRateKey) })
  #expect(lineRateBudget.contains("\t100000000000\t"))
  #expect(!lineRateBudget.contains("e+"))
  #expect(budgetRows.allSatisfy {
    let fields = $0.components(separatedBy: "\t")
    return fields.count == 7 && exactPositiveMeasurement(fields[3]) != nil
  })

  let artifacts = text.components(separatedBy: "\n").filter {
    $0.hasPrefix("performance-method-artifact\t")
  }
  #expect(artifacts.count == 3)
  #expect(artifacts.contains {
    $0.contains("workload-versions\tworkload-versions.tsv\ttarwin-workload-versions\tv1\tcollection-arch-serial-bound\tcanonical-budget-population")
  })
  #expect(artifacts.contains {
    $0.contains("workload-configuration\tworkload-configuration.tsv\ttarwin-workload-configuration\tv1\tcollection-arch-serial-bound\tcanonical-budget-population")
      && $0.contains("configuration-sha256-payload-configuration-utf8-hex")
  })
  #expect(artifacts.contains {
    $0.contains("compiler-options\tcompiler-options.txt\ttarwin-compiler-options\tv1\tcollection-arch-serial-bound\tcanonical-budget-population")
      && $0.contains("compiler-options-sha256-payload-options-utf8-hex")
  })
  #expect(text.contains(
    "linux-comparator-format\ttarwin-linux-comparator-evidence\tv1\tcollection-arch-serial-linux-build-bound\tcanonical-row-order\tkernel-series-mainline-stable\tkernel-version-decimal-mainline\tkernel-configuration-sha256-payload-configuration-utf8-hex\tcompiler-options-sha256-payload-options-utf8-hex"))
  #expect(text.contains("linux-comparator-requirement\tlatest-stable-mainline\tsame-hardware\tconfigured-per-workload\treviewable-release-configuration-toolchain"))
}
