import DocKit

/// DocKit conversion of `MM-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-025 — Object-level zstd recompression converts the object entry reference in place: the pool…", path: "tarwin/decisions/mm/mm-025-object-level-zstd-recompression-converts-the-object-entry-3074b7bd")
enum DecisionMM025ObjectLevelZstdRecompressionConvertsThe3074B7BD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Object-level zstd recompression converts the object entry reference in place: the pool publishes the replacement before dropping the old lz4 reference, clone-shared blocks convert only the calling object reference, and swap candidates are filtered to cold compressed blocks.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 recompression must compose with memory-object ownership or entries would reference freed blocks; §13.7 swaps only the compressed pool coldest segments, so warm blocks are never swap candidates.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 616, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
