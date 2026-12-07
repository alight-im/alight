import DocKit

/// DocKit conversion of `PR-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-002 — A probe declares at most 64 maps.", path: "tarwin/decisions/pr/pr-002-a-probe-declares-at-most-64-maps-attachment-db0e5d2d")
enum DecisionPR002AProbeDeclaresAtMost64DB0E5D2D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A probe declares at most 64 maps. Attachment compares the authenticated declaration and resolved map objects exactly, in order, and accounts all per-CPU copies against one composition-supplied byte quota before verification is pinned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27 limits entries per map but is silent on map count and aggregate memory. A small fixed count keeps attachment bounded without weakening the per-map limit; exact shape comparison is the only meaning of “declared maps match.”
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 333, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
