import DocKit

/// DocKit conversion of `TS-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-091 — Deadline-class validation imposes only the physical execution bounds budget ≤ deadline…", path: "tarwin/decisions/ts/ts-091-deadline-class-validation-imposes-only-the-physical-9d41db6f")
enum DecisionTS091DeadlineClassValidationImposesOnlyThe9D41DB6F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deadline-class validation imposes only the physical execution bounds budget ≤ deadline and budget ≤ period; it does not impose the constrained-deadline shortcut deadline ≤ period. A relative deadline that crosses later releases remains valid EDF ordering evidence, while utilization admission is still exactly budget/period.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 names budget, period and relative deadline independently and caps only budget consumption per period. Rejecting deadline > period would add a constrained-deadline model the specification never states; budget > period is instead impossible under the explicit per-period bound, and budget > deadline cannot meet the declared deadline even within one period.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1601, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
