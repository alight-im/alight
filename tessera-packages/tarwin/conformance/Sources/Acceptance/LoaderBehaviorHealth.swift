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
  guard loaderBehaviorNames[key] != nil else { return nil }
  return catalogBehaviorCoverageHealth(root: root, ref: ref, key: key, collection: collection)
}
