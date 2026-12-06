import Foundation

// The behavior row each on-target Storage case owes. A case is one
// behavioral requirement of the §34.1 Storage suite; the row certifies that
// its complete finite sequence of observations ran and whether every
// observation held.
let storageBehaviorNames = [
  "storage.trfs-format-reference": "trfs-format-reference",
  "storage.power-cut": "crash-consistency-power-cut",
  "storage.encryption": "encryption-paths",
  "storage.qos": "io-qos",
  "storage.native.inventory": "inventory",
  "storage.native.unenrolled-denied": "unenrolled-denied",
]

/// The behavior contract of one storage case. Native-transport cases are
/// generated from the machine inventory, so their stable catalog suffix is
/// derived rather than duplicated into a second table that could drift.
func storageBehaviorName(_ key: String) -> String? {
  if let behavior = storageBehaviorNames[key] { return behavior }
  guard key.hasPrefix("storage.native.") else { return nil }
  return keySuffixBehavior(key, prefix: "storage.native.")
}

func storageCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = storageBehaviorName(key) else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "storage-behavior",
    header: "tarwin-storage-health\tv1\t26.11.1",
    terminator: "end\ttarwin-storage-health",
    behaviors: [behavior])
}
