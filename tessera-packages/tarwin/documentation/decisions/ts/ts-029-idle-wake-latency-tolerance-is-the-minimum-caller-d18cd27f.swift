import DocKit

/// DocKit conversion of `TS-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-029 — Idle wake-latency tolerance is the minimum caller-supplied per-class tolerance across…", path: "tarwin/decisions/ts/ts-029-idle-wake-latency-tolerance-is-the-minimum-caller-d18cd27f")
enum DecisionTS029IdleWakeLatencyToleranceIsTheD18CD27F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Idle wake-latency tolerance is the minimum caller-supplied per-class tolerance across every resident thread's effective class, including sleeping and suspended residents. An empty CPU is unbounded, an unknown class has zero tolerance, and a nil governor state means the architecture uses its shallowest compatible wait.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 names the QoS mix but no numeric latency table or empty-mix rule. Using effective class preserves donation and work-interval urgency, counting residents is conservative because they can be wake targets, and the platform owns the unspecified numeric policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 670, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
