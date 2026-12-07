import Foundation

// Every suite that uses the behavior vocabulary seals the same shape in the
// definitions archive: one coverage contract row for the case and one row for
// every independently required behavior. The format comes from the catalog's
// single metadata surface so a sealed definition cannot drift from the parser
// or adapter-facing serializer.
func appendBehaviorDefinition(lines: inout [String], required: Set<String>, key: String) {
  guard required.contains(key), let format = behaviorEvidenceFormat(key: key) else { return }
  lines.append(
    "coverage\t\(key)\t\(format.health)\tv1\t\(format.rowKind):completed-passed")
  for behavior in format.behaviors {
    lines.append([format.rowKind, behavior, "required"].joined(separator: "\t"))
  }
}

func appendBehaviorDefinitions(
  lines: inout [String], required: Set<String>, names: [String: String]
) {
  for key in names.keys.sorted() {
    appendBehaviorDefinition(lines: &lines, required: required, key: key)
  }
}
