import DocKit

/// DocKit conversion of `MM-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-117 — Transparent large-page promotion requires every base page in the extent to be resident…", path: "tarwin/decisions/mm/mm-117-transparent-large-page-promotion-requires-every-base-page-2b1db9eb")
enum DecisionMM117TransparentLargePagePromotionRequiresEvery2B1DB9EB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transparent large-page promotion requires every base page in the extent to be resident in consecutive physical frame slots, including copy-on-write frames. File-cache leases, compressed blocks, swap slots and holes are not promotable even though leases count as committed memory for accounting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 permits promotion only for contiguous physical memory. Logical population alone can describe frames scattered by decommit/recommit or opaque pager leases whose physical ordering the memory object space cannot prove; failing closed preserves ordinary base-page translations without changing contents.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 844, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
