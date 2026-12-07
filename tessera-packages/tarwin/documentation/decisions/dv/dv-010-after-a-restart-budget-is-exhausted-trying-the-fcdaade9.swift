import DocKit

/// DocKit conversion of `DV-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-010 — After a restart budget is exhausted, trying the next matching driver is a new matching…", path: "tarwin/decisions/dv/dv-010-after-a-restart-budget-is-exhausted-trying-the-fcdaade9")
enum DecisionDV010AfterARestartBudgetIsExhaustedFCDAADE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        After a restart budget is exhausted, trying the next matching driver is a new matching round for the same node and uses the otherwise forbidden `Failed` to `Matching` edge. The restart budget and restart ordinal reset only when the candidate changes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.5.4 explicitly requires trying the next driver after exhaustion, while the §8.3 table has no edge for that transition. Treating it as a new matching round is the smallest reconciliation and does not create a general recovery path for the same failed driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1076, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
