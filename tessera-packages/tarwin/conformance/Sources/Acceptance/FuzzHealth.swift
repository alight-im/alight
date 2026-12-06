import Foundation

struct FuzzHealth: Equatable {
  let active: Bool
  let coverageEdges: Int
  let corpusEntries: Int
  let executions: Int
  let counterexamples: Int
  let failures: [String]
  let disabledMutations: [String]

  var healthy: Bool {
    active && coverageEdges > 0 && corpusEntries > 0 && executions > 0
      && counterexamples == 0 && failures.isEmpty && disabledMutations.isEmpty
  }
}

private func decimalInteger(_ text: String, positive: Bool) -> Int? {
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text)
  else { return nil }
  return positive ? (value > 0 ? value : nil) : value
}

private func fuzzRequirement(_ key: String) -> FuzzRequirement? {
  fuzzRequirements.first { $0.key == key }
}

private func fuzzLogURL(_ root: String, _ ref: Reference, _ key: String) -> URL {
  URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
}

// Parses the machine-readable health prefix of a continuous-fuzz capture.
// The prefix is deliberately strict: unknown or duplicated keys make the
// capture unverifiable instead of letting a prose log accidentally satisfy a
// train gate. Raw fuzzer output may follow the `end` row.
func continuousFuzzHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> FuzzHealth? {
  guard let requirement = fuzzRequirement(key) else { return nil }
  let url = fuzzLogURL(root, ref, key)
  guard captureExists(url), let handle = try? FileHandle(forReadingFrom: url)
  else { return nil }
  defer { try? handle.close() }
  // The health header belongs at the start of the capture. Bounding the read
  // keeps a multi-gigabyte fuzzer transcript from becoming a scoring cost.
  guard let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty
  else { return nil }
  // Raw fuzzer transcripts may be binary. Decode only through the ASCII
  // terminator; bytes after it are preserved in the archive but are not part
  // of the machine-readable health prefix.
  let marker = Data("end\ttarwin-fuzz-health\n".utf8)
  guard let end = data.range(of: marker) else { return nil }
  guard let text = String(data: data.prefix(end.upperBound), encoding: .utf8) else { return nil }
  var lines = text.components(separatedBy: .newlines).makeIterator()
  guard lines.next() == "tarwin-fuzz-health\tv1\t26.11.1" else { return nil }

  var singles: [String: String] = [:]
  var mutations: [String: Bool] = [:]
  var terminated = false
  while let line = lines.next() {
    if line == "end\ttarwin-fuzz-health" {
      terminated = true
      break
    }
    let fields = line.components(separatedBy: "\t")
    if fields.first == "mutation" {
      guard fields.count == 3, !fields[1].isEmpty, mutations[fields[1]] == nil,
        fields[2] == "enabled" || fields[2] == "disabled"
      else { return nil }
      mutations[fields[1]] = fields[2] == "enabled"
      continue
    }
    guard fields.count == 2, singles[fields[0]] == nil else { return nil }
    singles[fields[0]] = fields[1]
  }
  guard terminated else { return nil }

  let requiredKeys = [
    "collection", "key", "arch", "build", "run", "method", "surface", "inputs",
    "coverage-edges", "corpus-entries", "executions", "counterexamples", "failures", "active",
  ]
  guard Set(singles.keys) == Set(requiredKeys),
    singles["collection"] == collection.uuidString,
    singles["key"] == key,
    singles["arch"] == ref.arch,
    singles["build"] == ref.tarwin,
    singles["run"].map(safeID) == true,
    singles["method"] == requirement.method,
    singles["surface"] == requirement.surface,
    singles["inputs"] == requirement.inputs,
    let activeText = singles["active"],
    activeText == "true" || activeText == "false",
    let coverage = singles["coverage-edges"].flatMap({ decimalInteger($0, positive: true) }),
    let corpus = singles["corpus-entries"].flatMap({ decimalInteger($0, positive: true) }),
    let executions = singles["executions"].flatMap({ decimalInteger($0, positive: true) }),
    let counterexamples = singles["counterexamples"].flatMap({ decimalInteger($0, positive: false) }),
    let failureText = singles["failures"],
    !failureText.isEmpty
  else { return nil }

  let active = activeText == "true"
  let requiredMutations = requirement.mutations.components(separatedBy: ",")
  // The mutation rows are the controller-sealed population, not an arbitrary
  // subset or superset chosen by the adapter. Extra rows are malformed input
  // rather than stronger evidence because the archive must mean one exact
  // mutation contract everywhere it is reviewed.
  guard Set(mutations.keys) == Set(requiredMutations) else { return nil }
  let disabled = requiredMutations.filter { mutations[$0] == false }

  // `none` is the only empty-failure spelling. A nonempty list is exact
  // machine-readable vocabulary from the definition: punctuation-only fields
  // such as ",," must not collapse into an empty list and become a pass.
  let failures: [String]
  if failureText == "none" {
    failures = []
  } else {
    let vocabulary = Set(requirement.failure.components(separatedBy: ","))
    let listed = failureText.components(separatedBy: ",")
    guard listed.allSatisfy({ vocabulary.contains($0) }), Set(listed).count == listed.count
    else { return nil }
    failures = listed
  }
  return FuzzHealth(
    active: active, coverageEdges: coverage, corpusEntries: corpus, executions: executions,
    counterexamples: counterexamples, failures: failures, disabledMutations: disabled)
}

// A pass value is necessary but not sufficient for the continuous-fuzz cases:
// the capture must prove that it is a current health record for this exact
// collection, architecture and build. Malformed evidence is NOT VERIFIED;
// explicit inactivity, disabled mutations, counterexamples or listed failures
// are a FAIL.
private func coverageVerdict(
  root: String, ref: Reference, key: String, collection: UUID,
  health: CoverageHealth?
) -> Verdict {
  guard let value = evidence(root, ref, key, "tarwin", 1) else { return .missing }
  if value == "fail" { return .missed }
  guard value == "pass", let health else { return .missing }
  return health.healthy ? .passed : .missed
}

func suiteVerdict(root: String, ref: Reference, key: String, collection: UUID) -> Verdict {
  if key == "power.10000-cycles" {
    return powerCycleVerdict(root: root, ref: ref, collection: collection)
  }
  if limitRequirements.contains(where: { $0.key == key }) {
    return limitVerdict(root: root, ref: ref, key: key, collection: collection)
  }
  if traceBoundRequirements.contains(where: { $0.key == key }) {
    return traceBoundVerdict(root: root, ref: ref, key: key, collection: collection)
  }
  if key == "objects.types-rights-signals" {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: objectCoverageHealth(root: root, ref: ref, collection: collection))
  }
  if key == "syscall.valid-index" || key == "syscall.invalid-index" {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: syscallCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if key == "loader.relocations" {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: loaderRelocationCoverageHealth(root: root, ref: ref, collection: collection))
  }
  if key == "boot.ab-fallback" {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: bootABFallbackCoverageHealth(root: root, ref: ref, collection: collection))
  }
  if allocatorBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: allocatorCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if memoryBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: memoryCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if storageBehaviorName(key) != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: storageCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if securityBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: securityCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if platformBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: platformCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if trainBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: trainCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if traceBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: traceCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if loaderBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: loaderBehaviorCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if timeBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: timeCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if bootUpdateBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: bootUpdateCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if objectIPCBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: objectIPCCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if schedulingBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: schedulingCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if deviceBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: deviceCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if gpuBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: gpuCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if networkBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: networkCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if hypervisorBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: hypervisorCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if powerBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: powerCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if probeBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: probeCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if tvmmBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: tvmmCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if androidBehaviorNames[key] != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: androidCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  if diagnosticDefinition(forKey: key) != nil {
    return coverageVerdict(
      root: root, ref: ref, key: key, collection: collection,
      health: diagnosticCoverageHealth(root: root, ref: ref, key: key, collection: collection))
  }
  let value = evidence(root, ref, key, "tarwin", 1)
  guard fuzzRequirement(key) != nil else {
    return value == "pass" ? .passed : value == "fail" ? .missed : .missing
  }
  guard let value else { return .missing }
  if value == "fail" { return .missed }
  guard value == "pass" else { return .missing }
  guard let health = continuousFuzzHealth(root: root, ref: ref, key: key, collection: collection)
  else { return .missing }
  return health.healthy ? .passed : .missed
}
