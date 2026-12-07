import DocKit

/// DocKit conversion of `RC-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-019 — Cross-shard compressed-pool compaction moves immutable bytes, never the compressed-page…", path: "tarwin/decisions/rc/rc-019-cross-shard-compressed-pool-compaction-moves-immutable-2cf7e5bf")
enum DecisionRC019CrossShardCompressedPoolCompactionMoves2CF7E5BF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Cross-shard compressed-pool compaction moves immutable bytes, never the compressed-page identity: a slot keeps its issuing shard for identity and free-list ownership while recording the shard whose bytes currently hold the block. Each byte shard has an intrusive occupant list capped at one shard's fixed slot cardinality; final discard shifts only that list and removes bytes from the byte shard, while a cross-shard move needs no object-memory reverse-index migration because serial and slot never change. Moves fail atomically when the destination lacks byte room or occupant-list room.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 requires the background compactor to compact fragmented compressed segments but does not state how block identity survives movement. Stable identities are already published through memory-object backing entries and clone references, so moving metadata would force an unrelated owner migration on every compaction; separating byte occupancy from slot ownership makes compaction local to the pool while preserving exact accounting and bounded shard-sized maintenance. Tests: `crossShardCompactionMovesBytesWithoutChangingCompressedIdentity`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3011, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
