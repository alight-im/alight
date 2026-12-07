import DocKit

/// DocKit conversion of `MM-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-071 — Volatile contiguous memory is discarded all-or-nothing.", path: "tarwin/decisions/mm/mm-071-volatile-contiguous-memory-is-discarded-all-or-nothing-0c6d32fa")
enum DecisionMM071VolatileContiguousMemoryIsDiscardedAll0C6D32FA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Volatile contiguous memory is discarded all-or-nothing. Any wired frame vetoes the whole discard; otherwise every object entry is dropped, the physical base becomes zero, and lock survival is false. A later write, writable fault or pin rematerializes the object only as one fresh contiguous reserve run. Resize of a fully discarded object is metadata-only when shrinking and allocates one fresh run when growing. Clone snapshots may retain older reserve frames independently, so discard is exact object data loss even when those frames cannot yet return to the reserve.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera makes Discardable and Contiguous independent creation options, so creation cannot fail with an internal error. Partial discard is impossible without destroying physical contiguity, while moving memory that is not wired has no external DMA consumer. Whole-object discard plus whole-object rematerialization is therefore the natural coherent semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 791, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
