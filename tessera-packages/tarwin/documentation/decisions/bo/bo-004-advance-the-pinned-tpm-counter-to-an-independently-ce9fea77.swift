import DocKit

/// DocKit conversion of `BO-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-004 — Advance the pinned TPM counter to an independently confirmed boot set's security…", path: "tarwin/decisions/bo/bo-004-advance-the-pinned-tpm-counter-to-an-independently-ce9fea77")
enum DecisionBO004AdvanceThePinnedTpmCounterToCE9FEA77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Advance the pinned TPM counter to an independently confirmed boot set's security version using authorized, bounded single increments and a fresh pinned-name readback after each. Treat a missing acknowledgement or readback as an uncertain irreversible write and require a fresh read and authorization before retrying.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.5 requires advancement after confirmation; a TPM NV counter cannot be set directly, and a lost response cannot prove an increment did not occur.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 270, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
