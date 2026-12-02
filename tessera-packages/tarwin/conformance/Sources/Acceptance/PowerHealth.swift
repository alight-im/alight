import Foundation

struct PowerCycleHealth: Equatable {
  let successfulCycles: Int
  let failedCycles: Int

  var healthy: Bool { successfulCycles >= 10_000 && failedCycles == 0 }
}

private func powerDecimalInteger(_ text: String) -> Int? {
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
  return Int(text)
}

// Parses the machine-readable counter prefix required for the §34 power
// suite. A prose claim that "10k cycles passed" is not evidence: the archive
// must bind the exact collection, architecture, build and counters before
// whatever raw suspend/resume transcript follows the terminator.
func powerCycleHealth(root: String, ref: Reference, collection: UUID) -> PowerCycleHealth? {
  let key = "power.10000-cycles"
  let url = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  guard captureExists(url), let handle = try? FileHandle(forReadingFrom: url)
  else { return nil }
  defer { try? handle.close() }
  guard let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty else { return nil }
  let marker = Data("end\ttarwin-power-cycles\n".utf8)
  guard let end = data.range(of: marker) else { return nil }
  guard let text = String(data: data.prefix(end.upperBound), encoding: .utf8) else { return nil }
  var lines = text.components(separatedBy: .newlines).makeIterator()
  guard lines.next() == "tarwin-power-cycles\tv1\t26.11.1" else { return nil }

  var singles: [String: String] = [:]
  var terminated = false
  while let line = lines.next() {
    if line == "end\ttarwin-power-cycles" {
      terminated = true
      break
    }
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, singles[fields[0]] == nil else { return nil }
    singles[fields[0]] = fields[1]
  }
  guard terminated else { return nil }
  let required = ["collection", "key", "arch", "build", "successful-cycles", "failed-cycles"]
  guard Set(singles.keys) == Set(required),
    singles["collection"] == collection.uuidString,
    singles["key"] == key,
    singles["arch"] == ref.arch,
    singles["build"] == ref.tarwin,
    let successful = singles["successful-cycles"].flatMap(powerDecimalInteger),
    let failed = singles["failed-cycles"].flatMap(powerDecimalInteger)
  else { return nil }
  return PowerCycleHealth(successfulCycles: successful, failedCycles: failed)
}

func powerCycleVerdict(root: String, ref: Reference, collection: UUID) -> Verdict {
  guard let value = evidence(root, ref, "power.10000-cycles", "tarwin", 1) else { return .missing }
  if value == "fail" { return .missed }
  guard value == "pass" else { return .missing }
  guard let health = powerCycleHealth(root: root, ref: ref, collection: collection) else {
    return .missing
  }
  return health.healthy ? .passed : .missed
}
