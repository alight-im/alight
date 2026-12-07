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
  guard timeBehaviorNames[key] != nil else { return nil }
  return catalogBehaviorCoverageHealth(root: root, ref: ref, key: key, collection: collection)
}
