import DocKit

/// DocKit conversion of `AA-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-029 — A physical-LPI configuration table is indexed by INTID−8,192 and requires at least…", path: "tarwin/decisions/aa/aa-029-a-physical-lpi-configuration-table-is-indexed-by-09e7546c")
enum DecisionAA029APhysicalLpiConfigurationTableIs09E7546C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A physical-LPI configuration table is indexed by INTID−8,192 and requires at least `2^IDbits−8,192` bytes (rounded allocation is allowed). Masking and `Interrupt.complete` update only the byte's enable bit, preserve the six architectural priority bits and republish non-secure Group 1. Before invalidation the composition publishes the byte according to the table memory type: a system barrier for non-cacheable/shareable memory or a complete `DC CVAC` point-of-coherency clean for cacheable memory. It then uses direct `GICR_INVLPIR` invalidation only with machine-local DirectLPIS, GICR_CTLR.IR or RVPEID evidence and a bounded `GICR_SYNCR` wait; otherwise it uses the owning device's ITS INV command and completion rules.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.2 requires the kernel's interrupt handler to mask device interrupts and `Interrupt.complete` to unmask them, but does not encode the GIC LPI operation. For MSI/MSI-X the enable bit lives in memory rather than a distributor/redistributor register, so exact indexing, publication and invalidation are the boundary between a nominal bit change and an architectural mask. Direct invalidation is not universal; requiring explicit capability evidence avoids an ignored register write, while the ITS fallback preserves correctness on GICv3 implementations without it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1489, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
