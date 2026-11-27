import Foundation

// The behavior row each on-target Security case owes. The row certifies that
// the case's complete finite sequence of admission observations ran and
// whether every observation held.
let securityBehaviorNames = [
  "security.capability-only": "capability-only"
]

func securityCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = securityBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "security-behavior",
    header: "tarwin-security-health\tv1\t26.11.1",
    terminator: "end\ttarwin-security-health",
    behaviors: [behavior])
}
