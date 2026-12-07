import DocKit

/// DocKit conversion of `MM-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-017 — Swap metadata records whether each encrypted compressed frame includes the full packed per-granule tag area.", path: "tarwin/decisions/mm/mm-017-swap-metadata-records-whether-each-encrypted-compressed-05664baf")
enum DecisionMM017SwapMetadataRecordsWhetherEachEncrypted05664BAF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap metadata records whether each encrypted compressed frame includes the full packed per-granule tag area. It never stores a separate truncated allocation tag.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.6, 13.7 and 13.11 require tags to travel with compressed and swapped pages. The compressed frame already carries the complete tag area, so swap metadata needs only the authenticated tagged shape.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 608, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
