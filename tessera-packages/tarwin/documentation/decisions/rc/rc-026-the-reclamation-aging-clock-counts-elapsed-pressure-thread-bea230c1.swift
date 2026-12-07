import DocKit

/// DocKit conversion of `RC-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-026 — The reclamation aging clock counts elapsed pressure-thread passes since the last aging…", path: "tarwin/decisions/rc/rc-026-the-reclamation-aging-clock-counts-elapsed-pressure-thread-bea230c1")
enum DecisionRC026TheReclamationAgingClockCountsElapsedBEA230C1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The reclamation aging clock counts elapsed pressure-thread passes since the last aging epoch rather than carrying a countdown. The first pass starts an epoch; thereafter critical memory ages every pass, warning memory every second pass and other memory every fourth pass. A transition to greater urgency can open an epoch immediately, while relaxation preserves the passes already accrued since the last epoch. Epoch arithmetic saturates instead of wrapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.10 requires aging to find cold memory under pressure, but a countdown chosen under a different pressure level either delays critical aging behind stale idle state or restarts the silence interval when pressure relaxes. Counting elapsed passes keeps a machine hovering at a watermark steady in both directions and makes urgency affect the next epoch without manufacturing extra halvings. Tests: `agingClockAcceleratesImmediatelyWhenPressureBecomesCritical`, `agingClockDoesNotRestartAgingWhenPressureRelaxes`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 96, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
