import DocKit

/// DocKit conversion of `TS-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-014 — ThreadCreateContract.userStackBase is the first usable stack byte, not the bottom of the guard.", path: "tarwin/decisions/ts/ts-014-threadcreatecontract-userstackbase-is-the-first-usable-05639534")
enum DecisionTS014ThreadcreatecontractUserstackbaseIsTheFirstUsable05639534 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ThreadCreateContract.userStackBase` is the first usable stack byte, not the bottom of the guard. The required below-guard occupies the immediately preceding `userGuardBytes`, so creation fails if that range would underflow the address space.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 requires a guard below the user stack but not how the contract represents the boundary. Rejecting underflow prevents a contract that claims a nonexistent guard.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 656, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
