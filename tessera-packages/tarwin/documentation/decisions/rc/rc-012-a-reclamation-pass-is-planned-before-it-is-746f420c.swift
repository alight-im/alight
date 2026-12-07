import DocKit

/// DocKit conversion of `RC-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-012 — A reclamation pass is planned before it is executed (planReclaimPass): the goal is…", path: "tarwin/decisions/rc/rc-012-a-reclamation-pass-is-planned-before-it-is-746f420c")
enum DecisionRC012AReclamationPassIsPlannedBefore746F420C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A reclamation pass is planned before it is executed (`planReclaimPass`): the goal is divided over the rungs in ladder order, each rung asked for the full remaining goal capped at its candidates, so the executor walks a fixed bounded plan under the memory lock instead of scanning or reconsidering. The plan still assigns lower rungs their share when higher rungs partly cover the goal, because attempts are best-effort — a purgeable page may survive pinned — and what a rung cannot produce the next inherits.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The mechanisms live in tarwin-mm and the ordering in the ladder; neither says how much of each a pass does. Planning first is what keeps the memory lock hold time bounded by the plan rather than by what the pass happens to find.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2950, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
