import DocKit

/// DocKit conversion of `MM-182` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-182 — Swap-out migrates clone-shared compressed blocks by retargeting every exact owner…", path: "tarwin/decisions/mm/mm-182-swap-out-migrates-clone-shared-compressed-blocks-by-f59c851c")
enum DecisionMM182SwapOutMigratesCloneSharedCompressedF59C851C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap-out migrates clone-shared compressed blocks by retargeting every exact owner reference to one shared encrypted swap slot in a single serialized operation, using the compressed-owner reverse index; compressed-pool swap candidates therefore include shared blocks. This supersedes MM-021's private-only migration limitation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.7 says the compressed pool's coldest segments may be written to swap, while §13.10 requires reclamation before jetsam. Excluding shared compressed blocks would leave reclaimable memory unavailable merely because copy-on-write sharing exists. The exact owner index keeps migration cost proportional to that block's owners, and swap-slot refcounting preserves independent owner restoration and destruction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1691, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
