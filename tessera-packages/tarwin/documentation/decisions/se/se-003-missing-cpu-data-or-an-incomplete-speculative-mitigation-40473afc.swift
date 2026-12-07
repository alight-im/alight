import DocKit

/// DocKit conversion of `SE-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-003 — Missing CPU data or an incomplete speculative mitigation makes the CPU unsupported.", path: "tarwin/decisions/se/se-003-missing-cpu-data-or-an-incomplete-speculative-mitigation-40473afc")
enum DecisionSE003MissingCpuDataOrAnIncomplete40473AFC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Missing CPU data or an incomplete speculative mitigation makes the CPU unsupported. User-index masking is always active; vulnerable sibling pairs run only threads of one job or one side idle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 permits no optional hardening when the threat depends on the attacker sharing a core.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 501, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
