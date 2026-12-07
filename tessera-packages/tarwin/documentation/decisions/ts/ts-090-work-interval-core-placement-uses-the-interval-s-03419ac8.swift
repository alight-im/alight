import DocKit

/// DocKit conversion of `TS-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-090 — Work-interval core placement uses the interval's remaining-work demand as a floor over…", path: "tarwin/decisions/ts/ts-090-work-interval-core-placement-uses-the-interval-s-03419ac8")
enum DecisionTS090WorkIntervalCorePlacementUsesThe03419AC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Work-interval core placement uses the interval's remaining-work demand as a floor over the member's independent demand: the maximum of the two, never their sum. A wake composition that names an interval refuses a nonmember; multiple concurrent intervals are folded by their owner as a maximum before the single-interval composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.4 requires the scheduler to use interval history to choose cores but does not define composition with independent thread demand or multiple intervals. The interval estimate and independent demand describe the same member's execution, so summing would double-count work and overprovision cores; the maximum is the smallest energy-aware floor consistent with both. Refusing a nonmember prevents a caller error from silently degrading to interval-unaware placement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1600, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
