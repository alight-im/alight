import DocKit

/// DocKit conversion of `MM-167` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-167 — Transparent large-page contiguity treats a pinned file-cache lease as resident physical…", path: "tarwin/decisions/mm/mm-167-transparent-large-page-contiguity-treats-a-pinned-file-60d797bc")
enum DecisionMM167TransparentLargePageContiguityTreatsA60D797BC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transparent large-page contiguity treats a pinned file-cache lease as resident physical backing through the exact `leasePhysical` captured when the pager pinned the frame. Lease upgrade must preserve that address; the contiguity proof validates page alignment and consecutive physical frame numbers exactly as it does for allocator-owned frames. Unpinned file holes remain unpopulated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 states that anonymous memory and the file cache use large pages transparently when fully populated. Excluding file leases made the file-cache half impossible even though the pager lease is precisely the ownership evidence that the frame cannot move or be reused. The memory manager cannot infer pager frame order from tokens, so the pinned physical address captured at publication is the narrowest exact representation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1256, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
