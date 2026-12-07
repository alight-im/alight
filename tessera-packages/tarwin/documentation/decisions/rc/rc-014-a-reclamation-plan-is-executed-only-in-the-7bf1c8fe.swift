import DocKit

/// DocKit conversion of `RC-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-014 — A reclamation plan is executed only in the order it carries and only up to its goal (executePlan).", path: "tarwin/decisions/rc/rc-014-a-reclamation-plan-is-executed-only-in-the-7bf1c8fe")
enum DecisionRC014AReclamationPlanIsExecutedOnly7BF1C8FE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A reclamation plan is executed only in the order it carries and only up to its goal (`executePlan`). Each mechanism step is asked for exactly its assignment; a step that overreports is counted only up to the assignment, and underproduction is not inherited inside the pass. The next pass replans against fresh availability instead.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The plan already caps each rung at its candidates, so inherited debt inside one pass would either re-scan state the plan proved stale or overshoot memory the owner may be touching again. Counting overreports literally would let one defective mechanism silently defeat the bounded pass arithmetic every other consumer relies on. Tests: `PlanExecutorTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2962, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The identifier RC-014 appears 2 times in the markdown ledger; this is occurrence 1 in source order, preserved as a distinct row.
        """#)
    }
}
