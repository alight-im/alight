import Foundation

// The behavior row each on-target Storage case owes. A case is one
// behavioral requirement of the §34.1 Storage suite; the row certifies that
// its complete finite sequence of observations ran and whether every
// observation held.
let storageBehaviorNames = [
  "storage.power-cut": "crash-consistency-power-cut",
  "storage.encryption": "encryption-paths",
  "storage.qos": "io-qos",
]

func storageCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = storageBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "storage-behavior",
    header: "tarwin-storage-health\tv1\t26.11.1",
    terminator: "end\ttarwin-storage-health",
    behaviors: [behavior])
}
