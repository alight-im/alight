import Foundation

struct CoverageHealth: Equatable {
  let healthy: Bool
}

/// Reads the exact machine-readable prefix of one capture. The terminator is
/// structural only when it is a complete LF-terminated line, never when the
/// same bytes occur as a suffix or inside another line. Raw target output is
/// opaque audit material and may contain arbitrary binary bytes or control
/// characters, so the scan is byte-based and only the prefix is decoded as
/// UTF-8. Evidence families whose contract says observations follow the
/// terminator require at least one such byte; no evidence family may use a
/// header-only capture as an executed observation merely because the bytes
/// happen to decode.
func strictCapturePrefixAndRawText(
  captureURL url: URL, marker: String,
  maximumBytes: Int, requiresRawSuffix: Bool
) -> (prefix: String, raw: String?)? {
  guard captureExists(url), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
  defer { try? handle.close() }
  guard let data = try? handle.read(upToCount: maximumBytes), !data.isEmpty else { return nil }
  let markerBytes = Array(marker.utf8)
  var lineStart = data.startIndex
  while lineStart < data.endIndex {
    guard let lineEnd = data[lineStart...].firstIndex(of: 0x0a) else { return nil }
    if lineEnd - lineStart == markerBytes.count,
      data[lineStart..<lineEnd].elementsEqual(markerBytes)
    {
      let rawStart = data.index(after: lineEnd)
      guard !requiresRawSuffix || rawStart < data.endIndex,
        let text = String(data: data[..<rawStart], encoding: .utf8)
      else { return nil }
      return (text, String(data: data[rawStart...], encoding: .utf8))
    }
    lineStart = data.index(after: lineEnd)
  }
  return nil
}

func strictCapturePrefixText(
  captureURL url: URL, marker: String,
  maximumBytes: Int, requiresRawSuffix: Bool
) -> String? {
  strictCapturePrefixAndRawText(
    captureURL: url, marker: marker,
    maximumBytes: maximumBytes, requiresRawSuffix: requiresRawSuffix)?.prefix
}

func strictCapturePrefixText(
  root: String, ref: Reference, key: String, marker: String,
  maximumBytes: Int, requiresRawSuffix: Bool
) -> String? {
  let url = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  return strictCapturePrefixText(
    captureURL: url, marker: marker,
    maximumBytes: maximumBytes, requiresRawSuffix: requiresRawSuffix)
}

func coveragePrefixLines(root: String, ref: Reference, key: String, marker: String) -> [String]? {
  // The machine-readable coverage prefix is bounded input; nonempty raw
  // target output must follow it.
  strictCapturePrefixText(
    root: root, ref: ref, key: key, marker: marker,
    maximumBytes: 256 * 1024, requiresRawSuffix: true)?
    .components(separatedBy: "\n")
}

func commonCoverageFields(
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
