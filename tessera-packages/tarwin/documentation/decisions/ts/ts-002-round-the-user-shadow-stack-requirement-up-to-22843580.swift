import DocKit

/// DocKit conversion of `TS-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-002 — Round the user shadow-stack requirement up to a whole ISA page after the one-eighth/16…", path: "tarwin/decisions/ts/ts-002-round-the-user-shadow-stack-requirement-up-to-22843580")
enum DecisionTS002RoundTheUserShadowStackRequirement22843580 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Round the user shadow-stack requirement up to a whole ISA page after the one-eighth/16 KiB calculation, and require nonzero page-aligned kernel shadow-stack storage beside every kernel stack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 gives the user size but not allocation granularity, and section 8.3 requires kernel shadow storage without a portable capacity; whole pages are the smallest safe unit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 520, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
