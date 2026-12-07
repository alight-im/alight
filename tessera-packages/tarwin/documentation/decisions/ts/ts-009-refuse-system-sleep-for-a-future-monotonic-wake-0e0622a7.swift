import DocKit

/// DocKit conversion of `TS-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-009 — Refuse system sleep for a future Monotonic wake-source timer because Monotonic does not advance while asleep.", path: "tarwin/decisions/ts/ts-009-refuse-system-sleep-for-a-future-monotonic-wake-0e0622a7")
enum DecisionTS009RefuseSystemSleepForAFuture0E0622A7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Refuse system sleep for a future Monotonic wake-source timer because Monotonic does not advance while asleep. Non-wake timers remain deferred; Boot and UTC wake sources program the independent wake alarm.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17 combines stopped Monotonic time with wake sources but does not define their intersection; refusing sleep avoids early or silently lost wake-ups.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 546, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
