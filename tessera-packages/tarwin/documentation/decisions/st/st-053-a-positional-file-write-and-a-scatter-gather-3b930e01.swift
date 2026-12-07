import DocKit

/// DocKit conversion of `ST-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-053 — A positional file write, and a scatter/gather write as one concatenated range, is one…", path: "tarwin/decisions/st/st-053-a-positional-file-write-and-a-scatter-gather-3b930e01")
enum DecisionST053APositionalFileWriteAndA3B930E01 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A positional file write, and a scatter/gather write as one concatenated range, is one transaction: every page blob, mapping record and the length record are appended and published by one anchor (`TrfsVolume.writeRange`). A page the range covers in part is merged with the committed root's bytes of that page. A failure before the anchor publishes nothing of the range.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS.md requires a whole-page write or an EOF fragment to publish blob, mapping and length atomically and does not say how a write of several pages is grouped. One anchor per page costs two flushes per page and can leave a prefix of a write after a power cut; one transaction costs two flushes per write whatever its size (`testARangeWriteFlushesOnceHoweverManyPagesItHolds`) and a cut at every sector write leaves the old file or the whole write (`testAPowerCutAnywhereInARangeWriteLeavesTheOldFileOrTheWholeWrite`). Merging against the committed root is exact because a range names each page once.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1660, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
