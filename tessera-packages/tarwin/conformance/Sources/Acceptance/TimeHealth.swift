import Foundation

// The behavior row each Time case owes. The row certifies that the case's
// finite sequence of observations ran to its end and whether every
// observation held.
let timeBehaviorNames = [
  "time.clock-page": "clock-page",
  "time.timer-deadlines": "timer-deadlines",
]

func timeCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = timeBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "time-behavior",
    header: "tarwin-time-health\tv1\t26.11.1",
    terminator: "end\ttarwin-time-health",
    behaviors: [behavior])
}
