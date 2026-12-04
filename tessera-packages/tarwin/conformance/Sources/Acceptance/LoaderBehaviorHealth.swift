import Foundation

// The behavior row each signed-image loader case owes. The relocation case
// has its own architecture-exact finite population; these rows certify that
// the behavioral cases complete their finite observation sequences.
let loaderBehaviorNames = [
  "loader.image-integrity": "image-integrity",
  "loader.page-integrity": "page-integrity",
  "loader.expiry-revocation": "expiry-revocation",
  "loader.train-target": "train-target",
  "loader.trust-state": "trust-state",
]

func loaderBehaviorCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = loaderBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "loader-behavior",
    header: "tarwin-loader-health\tv1\t26.11.1",
    terminator: "end\ttarwin-loader-health",
    behaviors: [behavior])
}
