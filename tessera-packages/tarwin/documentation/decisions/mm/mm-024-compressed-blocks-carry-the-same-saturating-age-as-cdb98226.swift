import DocKit

/// DocKit conversion of `MM-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-024 — Compressed blocks carry the same saturating age as resident frames: storage starts hot…", path: "tarwin/decisions/mm/mm-024-compressed-blocks-carry-the-same-saturating-age-as-cdb98226")
enum DecisionMM024CompressedBlocksCarryTheSameSaturatingCDB98226 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compressed blocks carry the same saturating age as resident frames: storage starts hot, successful restore refreshes, aging scans halve, and only cold reclaim-path (LZ4) blocks are zstd recompression candidates. Swap write-out is not use.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 recompresses long-unused pages, so usage must be tracked after compression as well as before it. Reusing the resident aging model keeps one coldness discipline across both backing states; zstd blocks never recompress because they already carry the background codec.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 615, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
