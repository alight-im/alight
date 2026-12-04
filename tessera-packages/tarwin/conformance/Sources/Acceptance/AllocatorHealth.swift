import Foundation

// The behavior row each allocator case owes. A case is one behavioral
// requirement; the row certifies that its complete finite sequence of
// observations ran and whether every observation held.
let allocatorBehaviorNames = [
  "allocator.type-isolation": "type-isolation",
  "allocator.zero-tag-quarantine": "zero-tag-quarantine",
  "allocator.failure": "failure",
]

func allocatorCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = allocatorBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "allocator-behavior",
    header: "tarwin-allocator-health\tv1\t26.11.1",
    terminator: "end\ttarwin-allocator-health",
    behaviors: [behavior])
}
