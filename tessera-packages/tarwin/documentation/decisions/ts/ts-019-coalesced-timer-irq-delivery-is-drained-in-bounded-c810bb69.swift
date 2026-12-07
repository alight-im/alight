import DocKit

/// DocKit conversion of `TS-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-019 — Coalesced timer IRQ delivery is drained in bounded earliest-deadline batches.", path: "tarwin/decisions/ts/ts-019-coalesced-timer-irq-delivery-is-drained-in-bounded-c810bb69")
enum DecisionTS019CoalescedTimerIrqDeliveryIsDrainedC810BB69 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Coalesced timer IRQ delivery is drained in bounded earliest-deadline batches. A short caller buffer leaves undelivered timers armed for the next batch rather than dropping or prematurely disarming them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires coalescing but not how one wakeup delivers several timers. Bounded batches preserve fixed-storage kernel behavior; leaving the remainder armed is the only fail-closed outcome when posting capacity runs out.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 661, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
