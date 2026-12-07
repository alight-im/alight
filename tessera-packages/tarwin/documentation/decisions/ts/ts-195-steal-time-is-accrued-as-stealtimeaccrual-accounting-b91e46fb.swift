import DocKit

/// DocKit conversion of `TS-195` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-195 — Steal time is accrued as StealTimeAccrual: accounting starts from the record total at…", path: "tarwin/decisions/ts/ts-195-steal-time-is-accrued-as-stealtimeaccrual-accounting-b91e46fb")
enum DecisionTS195StealTimeIsAccruedAsStealtimeaccrualB91E46FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Steal time is accrued as `StealTimeAccrual`: accounting starts from the record total at the accrual's creation so earlier theft is never charged into it, each interval charges only the publication delta bounded by the interval itself, the unconsumed remainder of a coarse publication carries into later intervals exactly, and `ran` plus `stolen` always sums to the elapsed interval.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.7's accounting rule is that stolen time is charged to no thread. Charging the lifetime total would charge theft repeatedly; charging the unbounded delta would let one coarse publication erase arbitrarily much future thread time; dropping the remainder would lose time the host really stole. The carry-over invariant is the exact middle: every stolen nanosecond is charged against exactly one interval and no thread is charged for time it never received. Tests: `StealTimeAccrualTests` pre-accrual isolation, carry-over exactness, the sum invariant across irregular intervals and publications.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 31, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
