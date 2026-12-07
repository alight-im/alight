import DocKit

/// DocKit conversion of `HK-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-012 — Hosted timer metadata charges one occupied fixed TimerSlot stride for each live…", path: "tarwin/decisions/hk/hk-012-hosted-timer-metadata-charges-one-occupied-fixed-timerslot-a0786fb2")
enum DecisionHK012HostedTimerMetadataChargesOneOccupiedA0786FB2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted timer metadata charges one occupied fixed `TimerSlot` stride for each live registered timer object to the sole live process family able to reach the timer handle. Cross-process sharing, no live family, or a timer grant queued in IPC makes the slot external. Arming into a destination port does not transfer ownership, and unused slots in the global timer table remain kernel slack rather than object payload.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes object kernel memory in process footprint but does not say how fixed global object tables are divided. The occupied slot is the exact per-timer kernel record: it is reserved while the object lives and freed by final destruction, even if the timer is armed into a port owned elsewhere. Charging unused global capacity to whichever process created the last timer would be creator ownership and would repeat the failure HK-004 removed, so only occupied object payload enters process footprint.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 995, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
