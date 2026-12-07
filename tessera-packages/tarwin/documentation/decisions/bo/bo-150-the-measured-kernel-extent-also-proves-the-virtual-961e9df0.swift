import DocKit

/// DocKit conversion of `BO-150` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-150 — The measured kernel extent also proves the virtual image geometry.", path: "tarwin/decisions/bo/bo-150-the-measured-kernel-extent-also-proves-the-virtual-961e9df0")
enum DecisionBO150TheMeasuredKernelExtentAlsoProves961E9DF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The measured kernel extent also proves the virtual image geometry. Tarwin's loader installs one zero-based image extent by sliding it to the randomized virtual base, so `admitKernelImageExtent` refuses a length whose virtual extent wraps as `malformedKernelVirtualExtent`. Heap establishment requires that artifact on every architecture, validates allocator-range layout and IM-044 ordering without consuming the one-shot heap phase, and then refuses overlap between the independently randomized allocator range and the kernel image as exact pre-establishment `allocatorRangeOverlapsKernelImage` evidence. Adjacent nonoverlap remains valid and the refusal changes no machine or phase state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-149 proved the physical reservation but not that the kernel's virtual image and the independently randomized heap allocator range were disjoint. A valid upper-half allocator draw could otherwise cover kernel code or data and heap establishment would be consumed for destructive mappings. Making the same measured extent the authority for both physical admission and virtual overlap preserves randomized placement without weakening ownership. Tests: `EarlyBootCompositionTests` virtual-wrap, overlap, adjacency, ordering and nonconsumption cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 9, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
