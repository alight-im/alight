import Foundation

// The behavior row each Memory case owes. A case is one behavioral
// requirement of the §34.1 Memory suite; the row certifies that its complete
// finite sequences of observations ran and whether every observation held.
let memoryBehaviorNames = [
  "memory.cow": "copy-on-write",
  "memory.file": "file-mappings",
  "memory.compression-swap": "compression-swap",
  "memory.purge-jetsam": "purge-jetsam",
  "memory.large-pages": "large-pages",
  "memory.tags": "tags",
  "memory.sva": "shared-virtual-addressing",
]

func memoryCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard memoryBehaviorNames[key] != nil else { return nil }
  return catalogBehaviorCoverageHealth(root: root, ref: ref, key: key, collection: collection)
}
