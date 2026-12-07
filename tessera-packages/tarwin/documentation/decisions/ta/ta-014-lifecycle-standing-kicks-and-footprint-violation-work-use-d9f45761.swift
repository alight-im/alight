import DocKit

/// DocKit conversion of `TA-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-014 — Lifecycle standing kicks and footprint-violation work use intrusive FIFO chains rather…", path: "tarwin/decisions/ta/ta-014-lifecycle-standing-kicks-and-footprint-violation-work-use-d9f45761")
enum DecisionTA014LifecycleStandingKicksAndFootprintViolationD9F45761 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle standing kicks and footprint-violation work use intrusive FIFO chains rather than newest-first stacks. A kick or violation rearmed while an earlier record is being applied enters behind work that was already waiting, and chain state still survives recycling solely so a satisfied edge can be discarded without a removal scan.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TA-013 made memory-release retries fair, but the two older level-state chains were still LIFO: continually rearmed newest work could repeatedly occupy the head of a bounded pass while an already queued process never advanced. Both operations are collapsed level state, so no event ordering is required, but the bounded worker cannot be captured by continually refilled work. FIFO preserves the no-allocation intrusive representation and exact generation validation while making the liveness property local to each enqueue. Tests: `LifecycleIndexTests.testRearmedStandingWorkCannotPassAlreadyQueuedKicks`, `testRequeuedFootprintViolationCannotPassAlreadyQueuedWork`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 141, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
