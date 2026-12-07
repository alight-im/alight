import DocKit

/// DocKit conversion of `MM-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-077 — Memory creation and slicing reserve a composition binding before allocating the backing or minting a handle.", path: "tarwin/decisions/mm/mm-077-memory-creation-and-slicing-reserve-a-composition-binding-0de5b4c6")
enum DecisionMM077MemoryCreationAndSlicingReserveA0DE5B4C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory creation and slicing reserve a composition binding before allocating the backing or minting a handle. If publication fails, the fresh handle is removed before retiring the binding; failed destruction retains the object for retry on later creation or normal retirement. An unexpected failure to remove the handle returns Internal and preserves the reserved backing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A failed call must not lose ownership of a backing that cannot yet be destroyed. Reserving the binding first makes quota failure side-effect-free and gives every unpublished object a retryable owner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 797, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
