import DocKit

/// DocKit conversion of `ST-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-002 — A positional TRFS range read stops with an error on the first media or integrity…", path: "tarwin/decisions/st/st-002-a-positional-trfs-range-read-stops-with-an-d6a81c14")
enum DecisionST002APositionalTrfsRangeReadStopsD6A81C14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A positional TRFS range read stops with an error on the first media or integrity failure rather than converting that failure to EOF or a successful short read. Pages already authenticated may have been copied, but the failing page contributes no prefix to the destination.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS makes corruption distinct from absence and forbids unauthenticated prefixes of a user page. LibTessera permits short reads only as legitimate transfers, so an integrity failure cannot be reported as EOF; the all-or-nothing unit is the authenticated page, not the whole scatter/gather range.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1360, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
