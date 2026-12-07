import DocKit

/// DocKit conversion of `MM-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-112 — Cross-core TLB shootdown coordination uses monotonically increasing per-CPU mailboxes…", path: "tarwin/decisions/mm/mm-112-cross-core-tlb-shootdown-coordination-uses-monotonically-2ffbf357")
enum DecisionMM112CrossCoreTlbShootdownCoordinationUses2FFBF357 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Cross-core TLB shootdown coordination uses monotonically increasing per-CPU mailboxes and one serialized in-flight ticket. The target-residency snapshot is published once per CPU, broadcast invalidation is selected only when remote targets exist and the architecture operation synchronously supplies completion, and otherwise the initiating CPU performs its local invalidation while every other published target must acknowledge before backing reuse. Operation failure returns no completion evidence and leaves the coordinator idle for retry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §18.3 requires broadcast invalidation where the architecture has it and IPIs otherwise, while MM-052 leaves cross-core coordination to composition. A monotonic ticket separates stale acknowledgments from later generations, narrow target publication is the composition-visible benefit of ASIDs/PCIDs, and completion must mean invalidation rather than mere IPI delivery because recycled backing cannot wait on a CPU that never acknowledged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 831, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
