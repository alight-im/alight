import DocKit

/// DocKit conversion of `MM-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-085 — A sealed backing object cannot be modified through a Shared slice: copies, writable…", path: "tarwin/decisions/mm/mm-085-a-sealed-backing-object-cannot-be-modified-through-0b6cc247")
enum DecisionMM085ASealedBackingObjectCannotBe0B6CC247 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A sealed backing object cannot be modified through a Shared slice: copies, writable mappings and faults, commit/decommit, and DMA pins check the resolved backing as well as the view. Sealing refuses currently pinned pages, and volatile reclaim skips sealed objects. Previously installed writable translations still require revocation and TLB invalidation by the sealing composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.3 says sealing forbids further writes by anyone. Shared slices are live aliases, so checking only the slice's own seal would permit mutation of its sealed parent; already-published hardware permissions cannot be revoked by object metadata alone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 805, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
