import Foundation

struct CoverageHealth: Equatable {
  let healthy: Bool
}

private func coveragePrefixLines(root: String, ref: Reference, key: String, marker: String) -> [String]? {
  let url = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  guard captureExists(url), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
  defer { try? handle.close() }
  // The machine-readable prefix is bounded input; raw target output may
  // follow it. The terminator still has to be an exact LF-terminated line:
  // a byte substring embedded in another line, a suffix, or a final line
  // without LF is not a terminated capture.
  guard let data = try? handle.read(upToCount: 256 * 1024), !data.isEmpty,
    let text = String(data: data, encoding: .utf8)
  else { return nil }
  var position = text.startIndex
  while position < text.endIndex {
    let lineEnd = text[position...].firstIndex(of: "\n") ?? text.endIndex
    if lineEnd != text.endIndex, text[position..<lineEnd] == marker {
      return String(text[...lineEnd]).components(separatedBy: "\n")
    }
    guard lineEnd != text.endIndex else { break }
    position = text.index(after: lineEnd)
  }
  return nil
}

private func commonCoverageFields(
  _ lines: [String], header: String, terminator: String, key: String, ref: Reference,
  collection: UUID
) -> [Int: [String]]? {
  guard lines.first == header else { return nil }
  var singles: [String: String] = [:]
  var rows: [Int: [String]] = [:]
  var terminated = false
  for index in lines.indices.dropFirst() {
    let line = lines[index]
    if line == terminator {
      terminated = true
      break
    }
    // An end-prefixed row is not coverage data. In particular, a fake early
    // terminator must not cause the parser to ignore malformed trailing rows
    // before the real terminator required by the archive format.
    guard !line.hasPrefix("end\t") else { return nil }
    let fields = line.components(separatedBy: "\t")
    if fields.count == 2 {
      guard singles[fields[0]] == nil else { return nil }
      singles[fields[0]] = fields[1]
    } else {
      rows[index] = fields
    }
  }
  guard terminated,
    singles["collection"] == collection.uuidString,
    singles["key"] == key,
    singles["arch"] == ref.arch,
    singles["build"] == ref.tarwin,
    Set(singles.keys) == ["collection", "key", "arch", "build"]
  else { return nil }
  return rows
}

// The object suite is not a suite-wide assertion: the target capture must
// account for every type (including the two reserved rejection codes), every
// generic right and every signal in the controller-sealed population. Exact
// success vocabulary produces FAIL for an explicit wrong result; missing or
// malformed coverage remains NOT VERIFIED.
func objectCoverageHealth(root: String, ref: Reference, collection: UUID) -> CoverageHealth? {
  let key = "objects.types-rights-signals"
  guard let lines = coveragePrefixLines(
    root: root, ref: ref, key: key, marker: "end\ttarwin-object-coverage"),
    lines.last == "end\ttarwin-object-coverage" || lines.dropLast().last == "end\ttarwin-object-coverage",
    let rows = commonCoverageFields(
      lines, header: "tarwin-object-coverage\tv1\t26.11.1",
      terminator: "end\ttarwin-object-coverage", key: key, ref: ref,
      collection: collection)
  else { return nil }

  var outcomes: [String: String] = [:]
  for (_, fields) in rows {
    guard fields.count == 3, ["object-type", "object-right", "object-signal"].contains(fields[0]),
      !fields[1].isEmpty, !fields[2].isEmpty, outcomes[fields[0] + "\t" + fields[1]] == nil
    else { return nil }
    outcomes[fields[0] + "\t" + fields[1]] = fields[2]
  }

  var healthy = true
  var expected: [(String, String)] = objectTypeDefinitions.map {
    ("object-type\t" + String($0.code), $0.disposition == "defined" ? "defined-pass" : "reserved-rejected")
  }
  expected += objectRightDefinitions.map { ("object-right\t" + String($0.bit), "enforced") }
  expected += objectSignalDefinitions.map { ("object-signal\t" + String($0.bit), "observed") }
  guard outcomes.count == expected.count else { return nil }
  for (row, wanted) in expected {
    guard let actual = outcomes[row] else { return nil }
    if actual != wanted { healthy = false }
  }
  return CoverageHealth(healthy: healthy)
}

// Each valid-index capture accounts for one valid-argument execution of every
// train-numbered call. Each invalid-index capture independently accounts for
// rejection of invalid arguments through every numbered entry point. The call
// numbers and symbols come only from the controller's train-generated table.
func syscallCoverageHealth(root: String, ref: Reference, key: String, collection: UUID) -> CoverageHealth? {
  let valid = key == "syscall.valid-index"
  guard valid || key == "syscall.invalid-index",
    let lines = coveragePrefixLines(
      root: root, ref: ref, key: key, marker: "end\ttarwin-syscall-coverage"),
    lines.last == "end\ttarwin-syscall-coverage" || lines.dropLast().last == "end\ttarwin-syscall-coverage",
    let rows = commonCoverageFields(
      lines, header: "tarwin-syscall-coverage\tv1\t26.11.1",
      terminator: "end\ttarwin-syscall-coverage", key: key, ref: ref,
      collection: collection)
  else { return nil }

  // Call numbers are wire text here, not numeric input to reinterpret. The
  // controller emits canonical decimal; accepting "+1" or "01" as call 1
  // would no longer be exactly one row for the sealed population.
  var outcomes: [String: String] = [:]
  var symbols: [String: String] = [:]
  for (_, fields) in rows {
    guard fields.count == 4, fields[0] == "call",
      !fields[1].isEmpty, !fields[2].isEmpty, !fields[3].isEmpty,
      outcomes[fields[1]] == nil
    else { return nil }
    outcomes[fields[1]] = fields[3]
    symbols[fields[1]] = fields[2]
  }
  guard outcomes.count == syscallCallDefinitions.count else { return nil }
  let wanted = valid ? "valid-executed" : "invalid-rejected"
  var healthy = true
  for call in syscallCallDefinitions {
    let number = String(call.number)
    guard symbols[number] == call.symbol, let actual = outcomes[number]
    else { return nil }
    if actual != wanted { healthy = false }
  }
  return CoverageHealth(healthy: healthy)
}

// The loader relocation suite likewise enumerates the finite section 7.3
// population. Each row binds a nonempty execution of one relocation kind to
// the exact architecture-dependent outcome sealed in the definitions.
func loaderRelocationCoverageHealth(root: String, ref: Reference, collection: UUID) -> CoverageHealth? {
  let key = "loader.relocations"
  guard let lines = coveragePrefixLines(
    root: root, ref: ref, key: key, marker: "end\ttarwin-loader-relocation-coverage"),
    lines.last == "end\ttarwin-loader-relocation-coverage"
      || lines.dropLast().last == "end\ttarwin-loader-relocation-coverage",
    let rows = commonCoverageFields(
      lines, header: "tarwin-loader-relocation-coverage\tv1\t26.11.1",
      terminator: "end\ttarwin-loader-relocation-coverage", key: key, ref: ref,
      collection: collection)
  else { return nil }

  var outcomes: [String: String] = [:]
  for (_, fields) in rows {
    guard fields.count == 3, fields[0] == "loader-relocation",
      !fields[1].isEmpty, !fields[2].isEmpty, outcomes[fields[1]] == nil
    else { return nil }
    outcomes[fields[1]] = fields[2]
  }
  guard outcomes.count == loaderRelocationDefinitions.count else { return nil }
  var healthy = true
  for definition in loaderRelocationDefinitions {
    guard let actual = outcomes[definition.kind] else { return nil }
    if actual != definition.outcome(arch: ref.arch) { healthy = false }
  }
  return CoverageHealth(healthy: healthy)
}

// A diagnostic case must show the exact normative response for its exact
// code. The response row is deliberately singular: a capture that combines
// several diagnostics cannot prove which response belonged to this case.
func diagnosticCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let definition = diagnosticDefinition(forKey: key),
    let lines = coveragePrefixLines(
      root: root, ref: ref, key: key, marker: "end\ttarwin-diagnostic-health"),
    lines.last == "end\ttarwin-diagnostic-health"
      || lines.dropLast().last == "end\ttarwin-diagnostic-health",
    let rows = commonCoverageFields(
      lines, header: "tarwin-diagnostic-health\tv1\t26.11.1",
      terminator: "end\ttarwin-diagnostic-health", key: key, ref: ref,
      collection: collection),
    rows.count == 1, let fields = rows.values.first
  else { return nil }
  guard fields.count == 3, fields[0] == "diagnostic", !fields[1].isEmpty,
    !fields[2].isEmpty
  else { return nil }
  guard fields[1] == definition.code else { return nil }
  return CoverageHealth(healthy: fields[2] == definition.response)
}
