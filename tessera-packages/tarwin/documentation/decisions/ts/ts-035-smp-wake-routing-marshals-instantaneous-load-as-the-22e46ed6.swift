import DocKit

/// DocKit conversion of `TS-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-035 — SMP wake routing marshals instantaneous load as the count of ready or running threads on each CPU.", path: "tarwin/decisions/ts/ts-035-smp-wake-routing-marshals-instantaneous-load-as-the-22e46ed6")
enum DecisionTS035SmpWakeRoutingMarshalsInstantaneousLoad22E46ED6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SMP wake routing marshals instantaneous load as the count of ready or running threads on each CPU. Sleeping, suspended, receiving and serving slots add no load; the count is only a tiebreak after section 12.6 hard placement, demand and energy ordering.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 requires balancing but does not define load. Runnable count is queue-local, bounded and does not mistake EEVDF weight for utilization; donated service is represented by the donor or running slot rather than counting the server independently.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 667, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
