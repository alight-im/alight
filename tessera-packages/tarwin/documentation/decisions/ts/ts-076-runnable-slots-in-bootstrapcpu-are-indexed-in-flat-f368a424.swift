import DocKit

/// DocKit conversion of `TS-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-076 — Runnable slots in BootstrapCPU are indexed in flat per-class binary heaps held in the…", path: "tarwin/decisions/ts/ts-076-runnable-slots-in-bootstrapcpu-are-indexed-in-flat-f368a424")
enum DecisionTS076RunnableSlotsInBootstrapcpuAreIndexedF368A424 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Runnable slots in `BootstrapCPU` are indexed in flat per-class binary heaps held in the fixed queue storage: deadline class uses one absolute-deadline heap, while each EEVDF class has an eligible virtual-deadline heap and an ineligible virtual-start heap. Entries move from ineligible to eligible only when their class clock reaches their virtual start; key changes remove and reinsert the slot, and class clocks remain the ordering truth. Base-deadline residency is a bit mask for late-release accounting, and user-return-stopped runnable counts let fully frozen classes be skipped without dismantling heaps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 defines EEVDF ordering and section 12.3 deadline ordering, but neither specifies a run-queue index. Scanning every fixed slot on each wake, timer and yield made dispatch cost proportional to empty or unrelated resident state and could not meet section 12.11's sub-microsecond switch target. Splitting eligibility preserves the exact dispatch ordering rules while keeping hot insertion, removal and selection logarithmic in the 64-thread per-CPU capacity; all storage remains fixed and implicit allocation is still forbidden by section 8.2.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1437, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
