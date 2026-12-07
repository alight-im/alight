import DocKit

/// DocKit conversion of `EX-185` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-185 — forProcess is in the caller's job tree when the process's job is the caller's job or…", path: "tarwin/decisions/ex/ex-185-forprocess-is-in-the-caller-s-job-tree-bfc6bf17")
enum DecisionEX185ForprocessIsInTheCallerSBFC6BF17 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `forProcess` is in the caller's job tree when the process's job is the caller's job or below it; the check walks from that job up, one step for each level between them, under the job-tree lock. The `forProcess` field of `PickerOptions` is held to the same rule as the `forProcess` argument of `Grant.request` and `Authorization.request`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 14.3 states the rule for a set `forProcess` without saying whether the caller's own job counts; a child launched without a job of its own is in it, and 14.4's terminal brokers for exactly such a tool. The rule is about brokering, not about which call carries the field.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 975, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
