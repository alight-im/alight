import Foundation

// A behavior coverage capture binds completion and the observed result of
// each independently required behavior in one case. `completed-passed` is
// the only healthy outcome. A completed behavior with wrong behavior, or an
// incomplete behavior after wrong behavior was already observed, is FAIL;
// an incomplete behavior before any wrong observation is absent evidence
// (NOT VERIFIED), not an assertion about a mechanism it did not reach.
func behaviorCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID,
  rowKind: String, header: String, terminator: String, behaviors: [String]
) -> CoverageHealth? {
  guard let lines = coveragePrefixLines(root: root, ref: ref, key: key, marker: terminator),
    lines.last == terminator || lines.dropLast().last == terminator,
    let rows = commonCoverageFields(
      lines, header: header, terminator: terminator, key: key, ref: ref, collection: collection)
  else { return nil }

  var outcomes: [String: String] = [:]
  for (_, fields) in rows {
    guard fields.count == 3, fields[0] == rowKind,
      behaviors.contains(fields[1]), outcomes[fields[1]] == nil
    else { return nil }
    outcomes[fields[1]] = fields[2]
  }
  guard outcomes.count == behaviors.count else { return nil }
  var healthy = true
  for behavior in behaviors {
    guard let outcome = outcomes[behavior], outcome != "incomplete" else { return nil }
    switch outcome {
    case "completed-passed": break
    case "completed-failed", "failed-incomplete": healthy = false
    default: return nil
    }
  }
  return CoverageHealth(healthy: healthy)
}
