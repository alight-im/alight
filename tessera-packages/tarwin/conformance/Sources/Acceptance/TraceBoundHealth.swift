import Foundation

struct TraceBoundRequirement {
  let key, measurement, unit, bound: String

  var row: String {
    [
      "trace-bound", key, measurement, unit, bound, "tarwin-trace-bound-health", "v1",
      "collection,key,arch,build,measurement,unit,bound,samples,worst,violations",
    ].joined(separator: "\t")
  }
}

// Hard maxima are suite evidence, not geometric-mean performance budgets:
// averaging ten traces could hide one critical section that violated §12.9.
// The adapter therefore archives the worst traced section and the number of
// violations for every run, bound to the exact collection and build.
let traceBoundRequirements = [
  TraceBoundRequirement(
    key: "sched.preemption-critical-section",
    measurement: "preemption-disabled-critical-section-maximum",
    unit: "microseconds",
    bound: "20")
]

struct TraceBoundHealth: Equatable {
  let samples: Int
  let worst: Double
  let violations: Int
  let bound: Double

  var healthy: Bool {
    samples > 0 && violations == 0 && worst <= bound
  }
}

private func traceBoundInteger(_ text: String, positive: Bool) -> Int? {
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text)
  else { return nil }
  return positive ? (value > 0 ? value : nil) : value
}

private func traceBoundMeasurement(_ text: String) -> Double? {
  guard let value = Double(text), value >= 0, value.isFinite else { return nil }
  return value
}

private func traceBoundRequirement(_ key: String) -> TraceBoundRequirement? {
  traceBoundRequirements.first { $0.key == key }
}

// Parses the strict machine-readable prefix of one hard-latency-bound trace.
// Raw tracing output may follow the terminator, but cannot retroactively make
// a malformed or stale prefix valid.
func traceBoundHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> TraceBoundHealth? {
  guard let requirement = traceBoundRequirement(key) else { return nil }
  let url = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  guard captureExists(url), let handle = try? FileHandle(forReadingFrom: url)
  else { return nil }
  defer { try? handle.close() }
  guard let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty else { return nil }
  let marker = Data("end\ttarwin-trace-bound-health\n".utf8)
  guard let end = data.range(of: marker) else { return nil }
  guard let text = String(data: data.prefix(end.upperBound), encoding: .utf8) else { return nil }
  var lines = text.components(separatedBy: .newlines).makeIterator()
  guard lines.next() == "tarwin-trace-bound-health\tv1\t26.11.1" else { return nil }

  var singles: [String: String] = [:]
  var terminated = false
  while let line = lines.next() {
    if line == "end\ttarwin-trace-bound-health" {
      terminated = true
      break
    }
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, singles[fields[0]] == nil else { return nil }
    singles[fields[0]] = fields[1]
  }
  guard terminated else { return nil }

  let required = [
    "collection", "key", "arch", "build", "measurement", "unit", "bound", "samples",
    "worst", "violations",
  ]
  guard Set(singles.keys) == Set(required),
    singles["collection"] == collection.uuidString,
    singles["key"] == key,
    singles["arch"] == ref.arch,
    singles["build"] == ref.tarwin,
    singles["measurement"] == requirement.measurement,
    singles["unit"] == requirement.unit,
    singles["bound"] == requirement.bound,
    let bound = traceBoundMeasurement(requirement.bound),
    let samples = singles["samples"].flatMap({ traceBoundInteger($0, positive: true) }),
    let worst = singles["worst"].flatMap(traceBoundMeasurement),
    let violations = singles["violations"].flatMap({ traceBoundInteger($0, positive: false) })
  else { return nil }
  return TraceBoundHealth(samples: samples, worst: worst, violations: violations, bound: bound)
}

func traceBoundVerdict(root: String, ref: Reference, key: String, collection: UUID) -> Verdict {
  guard let value = evidence(root, ref, key, "tarwin", 1) else { return .missing }
  if value == "fail" { return .missed }
  guard value == "pass" else { return .missing }
  guard let health = traceBoundHealth(root: root, ref: ref, key: key, collection: collection)
  else { return .missing }
  return health.healthy ? .passed : .missed
}
