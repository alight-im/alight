import DocKit

/// DocKit conversion of `MM-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-067 — Contiguous memory objects resize in place.", path: "tarwin/decisions/mm/mm-067-contiguous-memory-objects-resize-in-place-shrinking-d65745d2")
enum DecisionMM067ContiguousMemoryObjectsResizeInPlaceD65745D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Contiguous memory objects resize in place. Shrinking releases exactly the removed tail back to the contiguous reserve; growth preserves the existing physical base and succeeds only when the adjacent reserve frames needed for the larger run are free. A zero-page contiguous object has no base to preserve, so later growth allocates a fresh contiguous run.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.3 lists resize as a memory-object operation and does not exempt contiguous objects, but a DMA object cannot silently move because its physical base is externally meaningful. In-place growth is the natural composition: it preserves every published address while making fragmentation failure explicit as OutOfMemory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 731, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
