import Foundation

// The independently required behaviour groups of the on-target A/B fallback
// case. The guest executes many individual observations inside each group;
// these rows bind completion and the observed outcome of the group itself to
// the collection, architecture and build. An incomplete group is absent
// evidence, never a failure of the kernel mechanism it did not finish.
let bootABFallbackBehaviors = [
  "fallback-countdown-and-confirmation",
  "exhaustion-recovery-and-refusal-charge",
  "power-loss-write-atomicity",
  "damage-rejection",
]

func bootABFallbackCoverageHealth(root: String, ref: Reference, collection: UUID) -> CoverageHealth? {
  let key = "boot.ab-fallback"
  guard let lines = coveragePrefixLines(
    root: root, ref: ref, key: key, marker: "end\ttarwin-boot-ab-fallback-health"),
    lines.last == "end\ttarwin-boot-ab-fallback-health"
      || lines.dropLast().last == "end\ttarwin-boot-ab-fallback-health",
    let rows = commonCoverageFields(
      lines, header: "tarwin-boot-ab-fallback-health\tv1\t26.11.1",
      terminator: "end\ttarwin-boot-ab-fallback-health", key: key, ref: ref,
      collection: collection)
  else { return nil }

  var outcomes: [String: String] = [:]
  for (_, fields) in rows {
    guard fields.count == 3, fields[0] == "boot-ab-fallback",
      bootABFallbackBehaviors.contains(fields[1]), outcomes[fields[1]] == nil
    else { return nil }
    outcomes[fields[1]] = fields[2]
  }
  guard outcomes.count == bootABFallbackBehaviors.count else { return nil }
  var healthy = true
  for behavior in bootABFallbackBehaviors {
    guard let outcome = outcomes[behavior], outcome != "incomplete" else { return nil }
    switch outcome {
    case "completed-passed": break
    case "completed-failed", "failed-incomplete": healthy = false
    default: return nil
    }
  }
  return CoverageHealth(healthy: healthy)
}
