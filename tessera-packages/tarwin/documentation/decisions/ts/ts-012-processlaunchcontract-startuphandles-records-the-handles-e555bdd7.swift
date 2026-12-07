import DocKit

/// DocKit conversion of `TS-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-012 — ProcessLaunchContract.startupHandles records the handles actually conferred by the…", path: "tarwin/decisions/ts/ts-012-processlaunchcontract-startuphandles-records-the-handles-e555bdd7")
enum DecisionTS012ProcesslaunchcontractStartuphandlesRecordsTheHandlesE555BDD7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ProcessLaunchContract.startupHandles` records the handles actually conferred by the bootstrap channel's Startup message. A missing or wrong bootstrap channel is invalid, while a missing Startup message confers zero startup handles; the 64-handle channel-message ceiling applies.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.4 states where startup authority travels and that missing authority confers nothing, but not how the launch contract reflects that outcome. Recording only conferred authority prevents the kernel contract from claiming handles the child never received.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 597, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
