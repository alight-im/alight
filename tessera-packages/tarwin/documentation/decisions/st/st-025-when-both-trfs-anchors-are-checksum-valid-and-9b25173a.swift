import DocKit

/// DocKit conversion of `ST-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-025 — When both TRFS anchors are checksum-valid and individually well formed, the…", path: "tarwin/decisions/st/st-025-when-both-trfs-anchors-are-checksum-valid-and-9b25173a")
enum DecisionST025WhenBothTrfsAnchorsAreChecksum9B25173A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When both TRFS anchors are checksum-valid and individually well formed, the higher-generation anchor's first-unused sector must be at least the lower-generation anchor's. A backward high-water mark makes the whole mount malformed rather than an older recoverable generation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS commits are append-only and branches keep the current high-water mark, but the mount rules describe each anchor's shape without stating this cross-anchor inequality. Enforcing it is the smallest demand-time check that prevents a later anchor from authorizing reuse of sectors committed in the earlier snapshot; when one anchor is blank or torn there is no trusted lower mark to compare.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1383, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
