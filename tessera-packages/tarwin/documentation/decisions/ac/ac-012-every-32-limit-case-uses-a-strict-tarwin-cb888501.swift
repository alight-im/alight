import DocKit

/// DocKit conversion of `AC-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-012 — Every §32 limit case uses a strict tarwin-limit-health v1 prefix bound to the fresh…", path: "tarwin/decisions/ac/ac-012-every-32-limit-case-uses-a-strict-tarwin-cb888501")
enum DecisionAC012Every32LimitCaseUsesACB888501 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every §32 limit case uses a strict `tarwin-limit-health` v1 prefix bound to the fresh collection UUID, exact architecture, build, rule and unit. Maximum-limit evidence records the accepted boundary count and rejected one-beyond count in decimal; the ring range records accepted 64 and 65,536-entry ends, rejected 63 and 65,537 outside ends, and one rejected in-range non-power count. Thread/handle policy limits and the channel-queue option must record `override exercised`; all other limits record `not-applicable`. Every pass records `cleanup complete` and `partial-success none`. Malformed structure is not verified, while incorrect counts, cleanup failure or partial success fail even when the result row says pass.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 32 demands boundary, one-beyond, override, cleanup and no-partial-success evidence but does not define a lab encoding. A strict count-bearing prefix prevents prose or parser constants from substituting for actual target observations; because the specification does not choose one in-range non-power ring size, the controller validates the mathematical property rather than inventing an extra normative input.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 491, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
