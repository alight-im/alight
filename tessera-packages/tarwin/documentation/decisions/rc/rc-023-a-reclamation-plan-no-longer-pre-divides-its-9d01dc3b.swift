import DocKit

/// DocKit conversion of `RC-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-023 — A reclamation plan no longer pre-divides its goal: every productive rung carries an…", path: "tarwin/decisions/rc/rc-023-a-reclamation-plan-no-longer-pre-divides-its-9d01dc3b")
enum DecisionRC023AReclamationPlanNoLongerPre9D01DC3B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A reclamation plan no longer pre-divides its goal: every productive rung carries an upper bound of the whole pass goal capped at its own candidates, and `executePlan` inherits underproduction down the ladder inside the same serialized pass. Each rung is invoked only for the deficit still owed after every cheaper rung produced what it could, execution stops the moment the goal is met, and a step that overreports is counted only up to its ask. This supersedes RC-014's no-inheritance rule.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.10.3 requires reclamation to keep free memory above the critical threshold but does not state how one pass responds when a cheap rung underproduces. Pre-division let a single pinned purgeable page stall the pass short of its goal while colder anonymous memory sat ready to compress, and the replan it forced cost a full availability snapshot per retry. Upper-bound assignment preserves strict order exactly — every cheaper rung is attempted to its whole bound before the next mechanism is invoked, so a pass still never compresses while purgeable memory it owed remains untried — while the deficit cap makes overshoot impossible. Tests: `executorInheritsUnderproductionDownTheLadderWithoutOvershoot`, `planAssignsRungsInLadderOrderUpToGoal`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3063, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
