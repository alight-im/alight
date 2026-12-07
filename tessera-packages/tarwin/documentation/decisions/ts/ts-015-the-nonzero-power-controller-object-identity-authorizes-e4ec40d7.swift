import DocKit

/// DocKit conversion of `TS-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-015 — The nonzero power-controller object identity authorizes clock suspend and resume…", path: "tarwin/decisions/ts/ts-015-the-nonzero-power-controller-object-identity-authorizes-e4ec40d7")
enum DecisionTS015TheNonzeroPowerControllerObjectIdentityE4EC40D7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The nonzero power-controller object identity authorizes clock suspend and resume separately from the Clock resource that authorizes UTC mutation. Either operation without its exact authority leaves kernel and published time unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 names Clock-resource authority for UTC but not sleep-transition authority. Suspend and resume change every clock domain, so they fail closed behind the power controller's object identity rather than compile-time trust.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 657, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
