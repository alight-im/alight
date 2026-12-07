import DocKit

/// DocKit conversion of `MM-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-121 — Large allocations accept any nonzero power-of-two alignment, including alignments above the base page size.", path: "tarwin/decisions/mm/mm-121-large-allocations-accept-any-nonzero-power-of-two-f0b6eea5")
enum DecisionMM121LargeAllocationsAcceptAnyNonzeroPowerF0B6EEA5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Large allocations accept any nonzero power-of-two alignment, including alignments above the base page size. Their reserved extent uses the page-rounded payload plus worst-case alignment padding before the payload and one guard page after it; the payload address is the first suitably aligned address at least one guard page into the slot. All non-payload bytes are guard space, slots remember their exact alignment and payload displacement, and retired ranges can be reused only for the same type and alignment layout.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The Swift kernel-profile `heap.alloc.raw` operation takes alignment dynamically and does not impose a page-size ceiling, while Tarwin §14 requires the heap allocator entry point to honor size, alignment and type. Rejecting over-page alignment made valid kernel-profile allocations impossible; reserving the alignment span is the smallest layout that works for every page-aligned slot base without changing type isolation or guard-page ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 854, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
