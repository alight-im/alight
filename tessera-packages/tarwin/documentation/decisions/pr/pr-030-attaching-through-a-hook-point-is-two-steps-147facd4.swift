import DocKit

/// DocKit conversion of `PR-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-030 — Attaching through a hook point is two steps: the attach transaction's publish step…", path: "tarwin/decisions/pr/pr-030-attaching-through-a-hook-point-is-two-steps-147facd4")
enum DecisionPR030AttachingThroughAHookPointIs147FACD4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Attaching through a hook point is two steps: the attach transaction's publish step claims the point for the image, and the image becomes visible to hits only after the whole transaction has returned success, together with its verified worst-case cost. The point enforces that cost, not just the global budget, on every hit. If the cost cannot be armed the attachment is detached again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Publication is the transaction's last fallible step, so a claim that loses to another attachment unwinds every pin. Making the image visible only after success means a hit never runs an image whose attachment record is still being written, and the per-image bound holds a probe to the cost its signed manifest declared (section 27.4 rule 2).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 361, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
