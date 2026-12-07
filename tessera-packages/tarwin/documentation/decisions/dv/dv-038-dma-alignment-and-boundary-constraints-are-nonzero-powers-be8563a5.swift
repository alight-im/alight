import DocKit

/// DocKit conversion of `DV-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-038 — DMA alignment and boundary constraints are nonzero powers of two, with zero boundary meaning unconstrained.", path: "tarwin/decisions/dv/dv-038-dma-alignment-and-boundary-constraints-are-nonzero-powers-be8563a5")
enum DecisionDV038DmaAlignmentAndBoundaryConstraintsAreBE8563A5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DMA alignment and boundary constraints are nonzero powers of two, with zero boundary meaning unconstrained. Scatter lists split an I/O-contiguous allocation at every boundary so no segment crosses one, cover every byte exactly once in ascending IOVA order, and impose no allocation-length limit beyond representability. Cache ownership is paired: CPU-owned → prepareForDevice → device-owned → completeFromDevice → CPU-owned; concurrent or out-of-order transitions are invalid, failed backend cache operations retain the prior owner, and release is valid exactly once while CPU-owned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §9.2 names alignment/boundary constraints, scatter lists and cache maintenance but not their precise representation or lifetime state machine. Boundary splitting is the standard meaning of a DMA boundary constraint; exact coverage prevents hidden byte loss or duplication. The paired ownership state machine is the smallest protocol that makes the non-coherent cache ordering enforceable without trusting driver comments, while refusing release of device-owned memory preserves Tarwin §19.4's synchronous invalidation discipline.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1146, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
