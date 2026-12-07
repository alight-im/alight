import DocKit

/// DocKit conversion of `EX-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-012 — Timer.set, setPeriodic and cancel require Write on the timer handle and Write on the destination port.", path: "tarwin/decisions/ex/ex-012-timer-set-setperiodic-and-cancel-require-write-on-c858e399")
enum DecisionEX012TimerSetSetperiodicAndCancelRequireC858E399 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Timer.set`, `setPeriodic` and `cancel` require Write on the timer handle and Write on the destination port. Slack is advisory: firing at the exact instant always conforms. Wake is accepted on any clock but only Boottime armings can wake the device. Re-arming cancels the pending arming, which completes Cancelled, because every submission is owed exactly one completion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 8.2 names no rights for timer operations and does not say what a replaced arming delivers. Write is the generic mutation right; the exactly-one-completion rule of section 2.4 forbids silently dropping the replaced arming.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 694, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
