import DocKit

/// DocKit conversion of `HV-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-007 — The vGICv3 and ITS are fixed-size value-type state inside the VM object, never class or heap objects.", path: "tarwin/decisions/hv/hv-007-the-vgicv3-and-its-are-fixed-size-value-948ab135")
enum DecisionHV007TheVgicv3AndItsAreFixed948AB135 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The vGICv3 and ITS are fixed-size value-type state inside the VM object, never class or heap objects. Logical device and collection tables are kernel-owned rather than guest memory; translation storage is a fixed 4,096-slot pool with naturally aligned power-of-two device allocations and direct base-plus-event lookup. Interrupt selection scans only architecture-fixed or VM-fixed bounds, never guest history or linked storage. MOVI/DISCARD validate the complete transition before mutation, acknowledgement requires the exact device/event/collection/INTID/CPU/priority tuple so a stale CPU-interface read cannot consume a reuse, and INV/INVALL are validation-only synchronization points because translations are read coherently rather than cached. A 1-of-N SPI selects the lowest-index participating enabled CPU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 puts the interrupt controller in the kernel but does not choose its table representation. Kernel-owned fixed value storage satisfies the no-implicit-allocation rule and prevents a guest from mutating translation memory concurrently with delivery; direct lookup and bounded scans keep cost independent of the number of commands previously issued. Exact tuple validation is required because architectural CPU-interface reads and later acknowledgement are separate operations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1200, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
