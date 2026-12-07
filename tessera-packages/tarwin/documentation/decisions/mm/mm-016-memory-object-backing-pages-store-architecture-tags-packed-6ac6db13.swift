import DocKit

/// DocKit conversion of `MM-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-016 — Memory-object backing pages store architecture tags packed four bits per 16-byte…", path: "tarwin/decisions/mm/mm-016-memory-object-backing-pages-store-architecture-tags-packed-6ac6db13")
enum DecisionMM016MemoryObjectBackingPagesStoreArchitecture6AC6DB13 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-object backing pages store architecture tags packed four bits per 16-byte granule, even granule in the low nibble. Tags live with the backing page: sharing observes them, copy-on-write copies them, and reuse or destruction of ordinary RAM clears them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.11 requires tags to survive compression and swap but does not define kernel metadata packing. Backing-page ownership is the architectural lifetime; the packed fixed form is caller-owned and covers the largest supported base page.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 607, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
