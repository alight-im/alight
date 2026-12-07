import DocKit

/// DocKit conversion of `TA-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-006 — ProcessTerminationContract names all six §11.5 death claimants — last-thread exit…", path: "tarwin/decisions/ta/ta-006-processterminationcontract-names-all-six-11-5-death-db262b94")
enum DecisionTA006ProcessterminationcontractNamesAllSix115DB262B94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ProcessTerminationContract` names all six §11.5 death claimants — last-thread exit, process exit, manage-authorized kill, unhandled crash, job kill and jetsam — and every claimant uses the same once-only `finish` edge. There is no priority order: whichever cause is accepted first owns the termination effects, and every later cause is refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.5 requires exactly one attributed death while crash and job kill race exit, direct kill and memory-pressure termination. Leaving those two claimants out of the contract made the cleanup/effect model unable to represent the section's complete causality even though the object layer already carries their public exit reasons. Test: `terminationClaimsCoverEveryCauseAndOnlyTheFirstWins`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 239, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
