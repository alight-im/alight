import DocKit

/// DocKit conversion of `MM-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-106 — Memory resize dispatches through the owning composition so a shrinking object can…", path: "tarwin/decisions/mm/mm-106-memory-resize-dispatches-through-the-owning-composition-so-b03ddfa1")
enum DecisionMM106MemoryResizeDispatchesThroughTheOwningB03DDFA1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory resize dispatches through the owning composition so a shrinking object can validate and release compressed and swapped tail references. Contexts without those providers fail closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Shrinking discards the removed pages, including their nonresident backing; the syscall layer cannot safely retire resources owned by another subsystem.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 825, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
