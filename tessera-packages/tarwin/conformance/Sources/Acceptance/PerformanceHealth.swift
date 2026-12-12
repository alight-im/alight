import Foundation

/// Machine-readable method evidence for one performance measurement. The
/// numeric TSV row says what was measured; this prefix says whether the run
/// was an independent, isolated sample whose workload, version, configuration
/// and toolchain can be compared with the other rows in its budget series. Its
/// machine processor population is the width the measurement claims to have
/// used or normalized against; budget scoring cross-binds that width to the
/// reference-ISA inventory so per-core evidence cannot invent a denominator.
/// Its execution identity is adapter-owned provenance for the one execution
/// that produced the raw capture; uniqueness across the series is a cross-row
/// method requirement rather than a per-row health bit.
struct PerformanceHealth: Equatable {
  let machineProcessors: UInt64
  /// Logical processors the measurement itself consumed or normalized across.
  /// This is deliberately separate from the machine's whole population: the
  /// 100 GbE one-flow target has a four-core measurement budget even when the
  /// server under test is wider.
  let measurementCores: UInt64
  /// TCP flow population for the one-flow line-rate measurement; nil for
  /// budgets whose method does not bind a network flow count.
  let networkFlows: UInt64?
  /// Ethernet link rate in bits per second for the line-rate measurement;
  /// nil outside that network target.
  let networkLinkBitsPerSecond: UInt64?
  let workload: String
  let workloadVersion: String
  let configuration: String
  let compiler: String
  let compilerOptions: String
  let statistic: String
  let execution: String
  let samples: UInt64
  let independent: Bool
  let isolated: Bool
  let rawComplete: Bool
  /// Whether the raw workload bytes prove the sealed seven-repetition probe
  /// experiment. Every budget other than `probe.trivial-ns` carries true:
  /// the flag is part of that one budget's method, not a general raw-text
  /// requirement for workloads whose output may be binary.
  let probeRawEvidenceComplete: Bool
  /// The best-round nanosecond difference whose exact quotient by 4,096 is
  /// cross-bound to the scored measurement row.
  let probeOverheadDifferenceNanoseconds: UInt64?
  /// The verified worst-case instruction cost the raw target evidence
  /// attributes to the signed probe image. One collection measures one probe
  /// on one machine under one build, so this figure is a series-consistency
  /// fact rather than a per-trial measurement: a trial naming a different
  /// verified cost either switched the probe image mid-series or transcribed
  /// the figures, and either way the ten rows no longer describe one
  /// experiment.
  let probeVerifiedWorstCaseInstructions: UInt64?

  /// Whether the capture satisfies the method rules that one row can prove
  /// by itself. Cross-row consistency is checked over the complete series.
  func healthy(key: String) -> Bool {
    let compilerPairConsistent = (compiler == "-") == (compilerOptions == "-")
    let compilerBound = compiler != "-" && compilerOptions != "-"
    let requiredWorkload = performanceRequiredWorkload(key)
    let lineRate = key == performanceOneFlowLineRateKey
    let networkValid =
      lineRate
      ? measurementCores <= performanceOneFlowLineRateMaximumCores && networkFlows == 1
        && networkLinkBitsPerSecond == performance100GbELineRateBitsPerSecond
      : networkFlows == nil && networkLinkBitsPerSecond == nil
    // The probe statistic is exactly seven interleaved repetitions, so its
    // sample population is exactly seven rather than merely at least seven:
    // a row claiming more samples than the sealed experiment shape contains
    // is claiming a different statistic, exactly as a mean would.
    let samplesValid =
      key == "probe.trivial-ns"
      ? samples == probeTrivialOverheadMinimumSamples
      : samples >= performanceMinimumSamples(key)
    return machineProcessors >= 1 && machineProcessors <= referenceMaximumLogicalCPUs
      && measurementCores >= 1 && measurementCores <= machineProcessors
      && (performanceExactMeasurementCores(key).map({ measurementCores == $0 }) ?? true)
      && networkValid
      && samplesValid && independent && isolated && rawComplete
      && statistic == performanceStatistic(key) && compilerPairConsistent
      && (!performanceCompilerBound(key) || compilerBound)
      && (requiredWorkload == nil || workload == requiredWorkload)
      && (key != "probe.trivial-ns" || probeRawEvidenceComplete)
  }
}

/// The statistic §34.2 requires a budget's per-trial value to represent.
/// Interactive and deadline targets are percentile-under-load measurements;
/// averaging or repeating an idle measurement cannot satisfy them. The probe
/// overhead target is the same isolated exact per-hit difference of best
/// round totals the on-target probe case measures: seven interleaved
/// repetitions of 4,096 unarmed-control and armed hook hits, so a single
/// interrupted or emulator-disturbed repetition cannot erase the measurement
/// while the hit population stays large enough to expose fixed hook cost.
func performanceStatistic(_ key: String) -> String {
  switch key {
  case "interactive.wake-p99-us": return "p99-under-load"
  case "deadline.release-p999-us": return "p999-under-load"
  case "switch.same-process-us", "switch.cross-process-us": return "measurement-under-load"
  case performanceOneFlowLineRateKey: return "one-flow-line-rate"
  case "probe.trivial-ns": return probeTrivialOverheadStatistic
  default: return "measurement"
  }
}

/// The sealed statistic name and repetition population of the trivial-probe
/// measurement. The spellings are numeric because they are the experiment,
/// not a documentation example: a row made from one long run, an arithmetic
/// mean, or a different repetition shape is measuring another statistic. The
/// sample count is repetitions because the clock is read around one complete
/// 4,096-hit round, not around every hit; the round population itself is part
/// of the sealed statistic rather than a batch size an adapter may choose.
let probeTrivialOverheadStatistic =
  "exact-per-hit-difference-of-best-armed-and-unarmed-7x4096-hit-rounds"
let probeTrivialOverheadMinimumSamples: UInt64 = 7
/// Hit population of one control or armed round in the sealed trivial-probe
/// statistic. The raw target evidence carries this shape explicitly.
let probeTrivialOverheadRounds: UInt64 = 4096
/// Definitions vocabulary binding the probe budget to machine-checkable raw
/// repetition totals rather than an adapter's unsupported sample-count claim.
let probeTrivialRawRepetitionTotalsRequired = "probe-raw-repetition-totals-required"
/// Definitions vocabulary binding the probe budget's sample population to
/// exactly the seven repetitions of the sealed experiment shape. The raw
/// figure rows carry the same shape: repetition rows outside one through
/// seven are a different experiment rather than additional evidence.
let probeTrivialExactSampleShapeRequired = "probe-exact-sample-shape-required"
/// Definitions vocabulary binding the verified worst-case instruction figure
/// to one consistent value across the series, because one collection
/// measures one signed probe image.
let probeTrivialVerifiedCostConsistent = "probe-verified-cost-series-consistent"
/// Definitions vocabulary binding the probe budget to clock start/end rows
/// whose arithmetic proves the alternating unarmed/armed repetition order.
let probeTrivialInterleavingTimestampsRequired = "probe-interleaving-timestamps-required"
/// Definitions vocabulary binding every figure-shaped raw row to the exact
/// `name SPACE decimal LF` form. A valueless, tab-delimited or otherwise
/// malformed figure row is contradictory machine evidence rather than prose.
let probeTrivialRawFigureRowsExact = "probe-raw-figure-rows-exact"
/// Hook-hit overhead is a per-CPU measurement: normalizing or averaging it
/// over a wider processor population measures a different experiment.
let probeTrivialOverheadMeasurementCores: UInt64 = 1

/// Exact positional decimal for a nanosecond difference divided by the sealed
/// 4,096-hit round population. The denominator is 2^12, so every quotient
/// terminates within twelve fractional decimal digits; emitting those digits
/// avoids the soundness loss of either binary floating point or a floored
/// integer nanosecond measurement.
func probeTrivialExactMeasurement(differenceNanoseconds: UInt64) -> String {
  let whole = differenceNanoseconds / probeTrivialOverheadRounds
  var remainder = differenceNanoseconds % probeTrivialOverheadRounds
  guard remainder != 0 else { return String(whole) }
  var fraction = ""
  while remainder != 0 {
    remainder *= 10
    fraction += String(remainder / probeTrivialOverheadRounds)
    remainder %= probeTrivialOverheadRounds
  }
  return String(whole) + "." + fraction
}

/// Budgets whose measurement width is part of the experiment rather than an
/// adapter choice. The value is exact, unlike the one-flow network target's
/// ceiling: a wider or narrower measurement is a different experiment even
/// when every other health row is consistent.
func performanceExactMeasurementCores(_ key: String) -> UInt64? {
  key == "probe.trivial-ns" ? probeTrivialOverheadMeasurementCores : nil
}

/// The §21.6 one-flow line-rate target is an absolute network measurement,
/// not one of the comparative §34.2 summary rows. Naming the key and Ethernet
/// rate once keeps the budget, definitions, parser and spec ledger tied to
/// the same machine-readable contract.
let performanceOneFlowLineRateKey = "net.tcp-one-flow-100gbe-line-rate"
let performance100GbELineRateBitsPerSecond: UInt64 = 100_000_000_000
let performanceOneFlowLineRateMaximumCores: UInt64 = 4

/// The least sample population from which the statistic of one trial can be
/// what it claims to be. A 99th percentile cannot be measured from fewer
/// than one hundred independent observations, nor a 99.9th percentile from
/// fewer than one thousand. The probe statistic names its hit-round shape
/// exactly, so its population is exactly the seven repetition observations
/// that shape contains rather than a minimum an adapter may exceed: health
/// evaluation binds that budget's sample count to equality in
/// `PerformanceHealth.healthy`. Reporting fewer anyway, or claiming a larger
/// population the sealed experiment does not contain, is a method failure
/// even when its number meets the budget.
func performanceMinimumSamples(_ key: String) -> UInt64 {
  switch performanceStatistic(key) {
  case "p99-under-load": return 100
  case "p999-under-load": return 1_000
  case probeTrivialOverheadStatistic: return probeTrivialOverheadMinimumSamples
  default: return 1
  }
}

/// The workload identity §34.2 names explicitly. Other rows are harness
/// measurements whose implementation belongs to the laboratory adapter, so
/// they bind a consistent adapter-chosen identity across the series instead;
/// these rows are not open to substitution because fio, iperf3, netperf,
/// SPEC CPU and SwiftPM are part of the normative benchmark itself.
func performanceRequiredWorkload(_ key: String) -> String? {
  if key.hasPrefix("fio.") { return "fio" }
  if key == "iperf3.tcp" { return "iperf3" }
  if key == "netperf.tcp_rr" { return "netperf" }
  if key.hasPrefix("spec2017.") { return "spec-cpu-2017" }
  if key == "swiftpm.tarwin-corpus" { return "swiftpm" }
  return nil
}

/// Workloads for which the toolchain is part of the comparison. SPEC is
/// explicit in §34.2; the two build benchmarks are equally meaningless when
/// one side uses a different compiler or option set.
func performanceCompilerBound(_ key: String) -> Bool {
  key == "spec2017.rate" || key == "spec2017.speed"
    || key == "swiftpm.tarwin-corpus" || key == "guest.kernel-build.rate"
}

/// Seals the exact v4 method vocabulary a laboratory adapter must emit for
/// one budget. The row is part of the immutable definitions artifact: generic
/// rows bind machine width, measurement width and the exact positional-decimal
/// geometric-mean scoring rule, while the one-flow network target additionally
/// binds its flow population, link rate and four-core
/// measurement ceiling so a faster aggregate experiment cannot masquerade as
/// the §21.6 single-flow target. The trivial-probe row additionally binds
/// machine-checked raw repetition totals, their interleaving clock evidence
/// and the exact figure-row syntax so the seven-sample health field cannot be
/// an unsupported adapter claim.
func performanceEvidenceRow(_ budget: Budget) -> String {
  var fields = [
    "performance-evidence", budget.name, "tarwin-performance-health", "v4",
    "unique-execution-required", "machine-processors-cross-bound", "measurement-cores-required",
    "measurement-cores-consistent", "positive-positional-decimal",
    "geometric-mean-exact-tenth-power",
    "maximum-measurement-bytes-" + String(exactPositionalMeasurementMaximumBytes),
    "maximum-result-row-bytes-" + String(resultRowMaximumBytes), performanceStatistic(budget.name),
    performanceCompilerBound(budget.name) ? "compiler-bound" : "compiler-not-bound",
    performanceRequiredWorkload(budget.name) ?? "adapter-selected-workload",
    "minimum-samples-" + String(performanceMinimumSamples(budget.name)),
  ]
  if budget.name == performanceOneFlowLineRateKey {
    fields += [
      "network-flows-1", "network-link-bits-per-second-100000000000",
      "maximum-measurement-cores-" + String(performanceOneFlowLineRateMaximumCores),
    ]
  }
  if let exactCores = performanceExactMeasurementCores(budget.name) {
    fields += ["exact-measurement-cores-" + String(exactCores)]
  }
  if budget.name == "probe.trivial-ns" {
    fields += [
      probeTrivialRawRepetitionTotalsRequired, probeTrivialExactSampleShapeRequired,
      probeTrivialVerifiedCostConsistent, probeTrivialInterleavingTimestampsRequired,
      probeTrivialRawFigureRowsExact,
    ]
  }
  return fields.joined(separator: "\t")
}

private func performanceDecimal(_ text: String) -> UInt64? {
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
  var value: UInt64 = 0
  for byte in text.utf8 {
    let digit = UInt64(byte - 48)
    let multiplied = value.multipliedReportingOverflow(by: 10)
    if multiplied.overflow { return nil }
    let added = multiplied.partialValue.addingReportingOverflow(digit)
    if added.overflow { return nil }
    value = added.partialValue
  }
  return value
}

/// The internally consistent trivial-probe figure set decoded from raw
/// workload output. The integer overhead row is validated as the floor
/// diagnostic the target emits, while the untruncated best-round difference
/// is kept separately for exact cross-binding with the positional decimal
/// measurement row. The verified worst-case instruction figure is retained
/// because it is the target's own evidence of which signed probe image was
/// measured, and one series measures one image.
struct ProbeTrivialRawEvidence {
  let overheadNanoseconds: UInt64
  let overheadDifferenceNanoseconds: UInt64
  let verifiedWorstCaseInstructions: UInt64
}

/// Decodes and validates the raw figure rows of the sealed trivial-probe
/// experiment. The target case emits figures as `name SPACE decimal LF`; raw
/// output may carry other prose or nested capture rows, but every occurrence
/// of one of these exact figure names must be well formed and unique. The
/// best rows must be the minima of the seven interleaved repetitions and the
/// integer per-hit rows must be the exact floors those totals imply. Every
/// round also carries the clock values bracketing it: the total must be the
/// exact end-start difference, and the fourteen ordered rounds must alternate
/// sides repetition by repetition in either unarmed-first or armed-first
/// order. Scoring derives the untruncated quotient from the best totals
/// themselves.
func probeTrivialRawEvidence(rawText: String) -> ProbeTrivialRawEvidence? {
  var relevant: Set<String> = [
    "rounds", "repetitions", "verified-worst-case-instructions",
    "unarmed-total-nanoseconds", "unarmed-hit-nanoseconds",
    "armed-total-nanoseconds", "armed-hit-nanoseconds",
    "hit-overhead-nanoseconds",
  ]
  for repetition in 1...probeTrivialOverheadMinimumSamples {
    for side in ["unarmed", "armed"] {
      relevant.insert("\(side)-repetition-\(repetition)-total-nanoseconds")
      relevant.insert("\(side)-repetition-\(repetition)-start-nanoseconds")
      relevant.insert("\(side)-repetition-\(repetition)-end-nanoseconds")
    }
  }

  func repetitionFigureName(_ name: String) -> Bool {
    // A repetition-indexed row is part of the experiment's figure family
    // whether or not its index is one of the sealed seven. Emitting an
    // eighth repetition, a zeroth repetition or a malformed index means the
    // target ran a different repetition shape; that is not the sealed
    // statistic, so the capture is method failure rather than extra evidence
    // the controller may ignore.
    for prefix in ["unarmed-repetition-", "armed-repetition-"] {
      if name.hasPrefix(prefix)
        && (name.hasSuffix("-total-nanoseconds") || name.hasSuffix("-start-nanoseconds")
          || name.hasSuffix("-end-nanoseconds"))
      {
        return true
      }
    }
    return false
  }

  var values: [String: [UInt64]] = [:]
  for line in rawText.components(separatedBy: "\n") {
    // Figure rows begin at the first byte and use exactly one space before
    // their decimal value. A line beginning with a figure name but using a
    // tab, omitting its value or otherwise misspelling the row boundary is
    // malformed machine evidence, not prose the controller may overlook.
    let firstBreak = line.firstIndex(where: { $0 == " " || $0 == "\t" })
    let firstTokenEnd = firstBreak ?? line.endIndex
    let firstToken = String(line[..<firstTokenEnd])
    if relevant.contains(firstToken) || repetitionFigureName(firstToken) {
      guard let firstBreak, line[firstBreak] == " " else { return nil }
    }
    guard let space = line.firstIndex(of: " ") else { continue }
    let name = String(line[..<space])
    if !relevant.contains(name) {
      if repetitionFigureName(name) { return nil }
      continue
    }
    let valueText = String(line[line.index(after: space)...])
    guard valueText.firstIndex(of: " ") == nil,
      let value = performanceDecimal(valueText)
    else { return nil }
    values[name, default: []].append(value)
  }

  func single(_ name: String) -> UInt64? {
    guard let row = values[name], row.count == 1 else { return nil }
    return row[0]
  }
  guard single("rounds") == probeTrivialOverheadRounds,
    single("repetitions") == probeTrivialOverheadMinimumSamples,
    let verifiedCost = single("verified-worst-case-instructions"), verifiedCost != 0,
    let unarmedBest = single("unarmed-total-nanoseconds"),
    let unarmedHit = single("unarmed-hit-nanoseconds"),
    let armedBest = single("armed-total-nanoseconds"),
    let armedHit = single("armed-hit-nanoseconds"),
    let overhead = single("hit-overhead-nanoseconds")
  else { return nil }

  struct Round {
    let start: UInt64
    let end: UInt64
    let total: UInt64
  }
  var unarmedRounds: [Round] = []
  var armedRounds: [Round] = []
  for repetition in 1...probeTrivialOverheadMinimumSamples {
    func round(_ side: String) -> Round? {
      guard let start = single("\(side)-repetition-\(repetition)-start-nanoseconds"),
        let end = single("\(side)-repetition-\(repetition)-end-nanoseconds"),
        let total = single("\(side)-repetition-\(repetition)-total-nanoseconds"),
        end > start, end - start == total, total != 0
      else { return nil }
      return Round(start: start, end: end, total: total)
    }
    guard let unarmed = round("unarmed"), let armed = round("armed")
    else { return nil }
    unarmedRounds.append(unarmed)
    armedRounds.append(armed)
  }

  // Interleaving is sequence evidence, not a prose claim. Choose the side
  // whose first round completes first, then require the alternating chain
  // through all seven repetitions: control, probe, control, probe (or the
  // exact reverse). Running every control round before every probe round can
  // satisfy individual non-overlap inequalities while being a different
  // experiment, so the cross-repetition edges are part of validation.
  let unarmedFirst = unarmedRounds[0].end <= armedRounds[0].start
  let armedFirst = armedRounds[0].end <= unarmedRounds[0].start
  guard unarmedFirst != armedFirst else { return nil }
  for index in 0..<Int(probeTrivialOverheadMinimumSamples) {
    let first = unarmedFirst ? unarmedRounds[index] : armedRounds[index]
    let second = unarmedFirst ? armedRounds[index] : unarmedRounds[index]
    guard first.end <= second.start else { return nil }
    if index + 1 < Int(probeTrivialOverheadMinimumSamples) {
      let nextFirst = unarmedFirst ? unarmedRounds[index + 1] : armedRounds[index + 1]
      guard second.end <= nextFirst.start else { return nil }
    }
  }

  let unarmedTotals = unarmedRounds.map(\.total)
  let armedTotals = armedRounds.map(\.total)
  guard unarmedTotals.min() == unarmedBest, armedTotals.min() == armedBest,
    unarmedHit == unarmedBest / probeTrivialOverheadRounds,
    armedHit == armedBest / probeTrivialOverheadRounds
  else { return nil }
  let difference = armedBest > unarmedBest ? armedBest - unarmedBest : 0
  guard overhead == difference / probeTrivialOverheadRounds else { return nil }
  return ProbeTrivialRawEvidence(
    overheadNanoseconds: overhead, overheadDifferenceNanoseconds: difference,
    verifiedWorstCaseInstructions: verifiedCost)
}

private func lowerHexDigest(_ text: String) -> Bool {
  text.utf8.count == 64
    && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

/// Parses the strict health prefix of one performance capture. Raw workload
/// output may follow the terminator, but the header itself is exact: every
/// field is present once in the sealed order, bound to the collection,
/// machine, build, key, comparator system, trial, execution identity and
/// sealed unit. Unknown or reordered vocabulary is malformed evidence rather
/// than a failed measurement method.
func performanceHealth(
  root: String, ref: Reference, key: String, system: String, trial: Int,
  unit: String, collection: UUID
) -> PerformanceHealth? {
  let url = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("\(system)-\(trial).log")
  guard let capture = strictCapturePrefixAndRawText(
    captureURL: url, marker: "end\ttarwin-performance-health",
    maximumBytes: 64 * 1024, requiresRawSuffix: true)
  else { return nil }
  let probeEvidence =
    key == "probe.trivial-ns"
    ? capture.raw.flatMap(probeTrivialRawEvidence(rawText:)) : nil
  return performanceHealth(
    text: capture.prefix, ref: ref, key: key, system: system, trial: trial, unit: unit,
    collection: collection,
    probeRawEvidenceComplete: key != "probe.trivial-ns" || probeEvidence != nil,
    probeOverheadDifferenceNanoseconds: probeEvidence?.overheadDifferenceNanoseconds,
    probeVerifiedWorstCaseInstructions: probeEvidence?.verifiedWorstCaseInstructions)
}

/// Parses exactly one canonical performance-health prefix after raw workload
/// bytes have been separated. The archive parser and the adapter-facing
/// serializer share this operation so generated bytes and accepted bytes are
/// the same contract rather than merely similar text.
func performanceHealth(
  text: String, ref: Reference, key: String, system: String, trial: Int,
  unit: String, collection: UUID,
  probeRawEvidenceComplete: Bool = true, probeOverheadDifferenceNanoseconds: UInt64? = nil,
  probeVerifiedWorstCaseInstructions: UInt64? = nil
) -> PerformanceHealth? {
  var lines = text.components(separatedBy: .newlines).makeIterator()
  guard lines.next() == "tarwin-performance-health\tv4\t26.11.1" else { return nil }

  var names = [
    "collection", "key", "arch", "serial", "machine-processors", "measurement-cores",
  ]
  if key == performanceOneFlowLineRateKey {
    names += ["network-flows", "network-link-bits-per-second"]
  }
  names += [
    "system", "build", "trial",
    "execution", "workload", "workload-version", "configuration", "compiler", "compiler-options",
    "statistic", "unit", "samples", "independent", "interference", "raw-evidence",
  ]
  var singles: [String: String] = [:]
  var terminated = false
  var position = 0
  while let line = lines.next() {
    if line == "end\ttarwin-performance-health" {
      terminated = true
      break
    }
    guard position < names.count, line.hasPrefix(names[position] + "\t") else { return nil }
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, singles[fields[0]] == nil else { return nil }
    singles[fields[0]] = fields[1]
    position += 1
  }
  guard terminated, position == names.count else { return nil }

  let lineRate = key == performanceOneFlowLineRateKey
  guard Set(singles.keys) == Set(names),
    singles["collection"] == collection.uuidString,
    singles["key"] == key,
    singles["arch"] == ref.arch,
    singles["serial"] == ref.serial,
    let machineProcessors = singles["machine-processors"].flatMap(performanceDecimal),
    let measurementCores = singles["measurement-cores"].flatMap(performanceDecimal),
    singles["system"] == system,
    singles["build"] == evidenceBuild(ref, system: system),
    singles["trial"].flatMap(performanceDecimal) == UInt64(trial),
    let execution = singles["execution"], safeID(execution),
    let workload = singles["workload"], safeID(workload),
    let workloadVersion = singles["workload-version"], safeID(workloadVersion),
    let configuration = singles["configuration"], lowerHexDigest(configuration),
    let compiler = singles["compiler"], compiler == "-" || safeID(compiler),
    let compilerOptions = singles["compiler-options"],
    compilerOptions == "-" || lowerHexDigest(compilerOptions),
    let statistic = singles["statistic"],
    ["measurement", "p99-under-load", "p999-under-load", "measurement-under-load",
     "one-flow-line-rate", probeTrivialOverheadStatistic].contains(statistic),
    singles["unit"] == unit,
    let samples = singles["samples"].flatMap(performanceDecimal),
    let independentText = singles["independent"], independentText == "yes" || independentText == "no",
    let interference = singles["interference"], interference == "isolated" || interference == "shared",
    let raw = singles["raw-evidence"], raw == "complete" || raw == "incomplete"
  else { return nil }

  // Network topology fields exist only in the line-rate capture's sealed
  // vocabulary. Keeping them optional in the parsed representation makes it
  // impossible for another budget to smuggle in a flow-count or link-speed
  // claim, while making their absence in the one budget that needs them
  // malformed rather than a zero-valued measurement.
  let networkFlows: UInt64?
  let networkLinkBitsPerSecond: UInt64?
  if lineRate {
    guard let flows = singles["network-flows"].flatMap(performanceDecimal),
      let link = singles["network-link-bits-per-second"].flatMap(performanceDecimal)
    else { return nil }
    networkFlows = flows
    networkLinkBitsPerSecond = link
  } else {
    networkFlows = nil
    networkLinkBitsPerSecond = nil
  }

  return PerformanceHealth(
    machineProcessors: machineProcessors, measurementCores: measurementCores,
    networkFlows: networkFlows, networkLinkBitsPerSecond: networkLinkBitsPerSecond,
    workload: workload, workloadVersion: workloadVersion, configuration: configuration,
    compiler: compiler, compilerOptions: compilerOptions, statistic: statistic,
    execution: execution, samples: samples, independent: independentText == "yes",
    isolated: interference == "isolated",
    rawComplete: raw == "complete",
    probeRawEvidenceComplete: probeRawEvidenceComplete,
    probeOverheadDifferenceNanoseconds: probeOverheadDifferenceNanoseconds,
    probeVerifiedWorstCaseInstructions: probeVerifiedWorstCaseInstructions)
}

/// A budget comparison is meaningful only when every system and trial used
/// the same measurement width, workload identity, version, canonical
/// configuration digest and compiler binding. The controller cannot know
/// which width or compiler is correct for an adapter-selected method, but it
/// can reject a series whose operator changed those inputs mid-run.
func performanceSeriesConsistent(_ healths: [PerformanceHealth]) -> Bool {
  guard let first = healths.first else { return false }
  // The verified probe cost is nil for every budget outside the trivial
  // probe, so the equality is vacuous there. For the probe series it is the
  // target-emitted identity of the measured image: unlike the adapter-claimed
  // workload and configuration fields, a divergence here is machine evidence
  // contradicting itself, and no laboratory explanation can reconcile it
  // with one unchanged experiment.
  return healths.allSatisfy {
    $0.measurementCores == first.measurementCores && $0.workload == first.workload
      && $0.workloadVersion == first.workloadVersion
      && $0.configuration == first.configuration && $0.compiler == first.compiler
      && $0.compilerOptions == first.compilerOptions
      && $0.probeVerifiedWorstCaseInstructions == first.probeVerifiedWorstCaseInstructions
  }
}

/// Ten trials are independent evidence only when none of their execution
/// identities is reused. The identifier is adapter-owned provenance, so this
/// check cannot prove what happened in the laboratory; it does make copied or
/// replayed samples machine-visible instead of letting ten identical rows
/// masquerade as ten runs. Review uses the identities to inspect machine
/// reservation and raw capture provenance.
func performanceSeriesHasIndependentExecutions(_ healths: [PerformanceHealth]) -> Bool {
  Set(healths.map(\.execution)).count == healths.count
}
