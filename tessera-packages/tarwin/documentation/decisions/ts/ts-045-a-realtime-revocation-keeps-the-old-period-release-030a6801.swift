import DocKit

/// DocKit conversion of `TS-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-045 — A realtime revocation keeps the old period, release anchor and consumed period service…", path: "tarwin/decisions/ts/ts-045-a-realtime-revocation-keeps-the-old-period-release-030a6801")
enum DecisionTS045ARealtimeRevocationKeepsTheOld030A6801 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A realtime revocation keeps the old period, release anchor and consumed period service as dormant cooldown state after zeroing the reservation, relative deadline, budget capacity and remaining budget. Run-queue migration carries that dormant state exactly; it neither makes the non-realtime thread a deadline thread nor permits a different-period readmission before the old period expires.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-016 makes consumed deadline service survive temporary QoS demotion but does not say how migration interacts with the cooldown. The state belongs to the thread rather than one CPU because the monotonic release clock is shared; discarding it at migration would replenish budget or rephase periods across a CPU boundary, while treating it as an active reservation would violate revocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 871, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
