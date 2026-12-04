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
  guard let behavior = memoryBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "memory-behavior",
    header: "tarwin-memory-health\tv1\t26.11.1",
    terminator: "end\ttarwin-memory-health",
    behaviors: [behavior])
}
