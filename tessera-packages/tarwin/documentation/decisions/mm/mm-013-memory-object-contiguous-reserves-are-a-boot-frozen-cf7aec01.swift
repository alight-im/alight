import DocKit

/// DocKit conversion of `MM-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-013 — Memory-object contiguous reserves are a boot-frozen page bitmap borrowed by the object space.", path: "tarwin/decisions/mm/mm-013-memory-object-contiguous-reserves-are-a-boot-frozen-cf7aec01")
enum DecisionMM013MemoryObjectContiguousReservesAreACF7AEC01 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-object contiguous reserves are a boot-frozen page bitmap borrowed by the object space. Ordinary demand pages never consume marked pages; contiguous objects allocate only runs of marked free pages.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.4 requires reserved regions sized at boot but not their kernel representation. A caller-owned bitmap supports multiple disjoint regions without implicit allocation and keeps the reserve boundary explicit rather than depending on allocation order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 604, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
