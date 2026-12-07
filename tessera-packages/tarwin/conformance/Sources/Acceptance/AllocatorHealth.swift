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
  guard allocatorBehaviorNames[key] != nil else { return nil }
  return catalogBehaviorCoverageHealth(root: root, ref: ref, key: key, collection: collection)
}
