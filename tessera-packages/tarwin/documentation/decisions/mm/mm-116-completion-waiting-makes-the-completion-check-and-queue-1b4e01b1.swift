import DocKit

/// DocKit conversion of `MM-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-116 — Completion waiting makes the completion check and queue insertion one wait-queue-locked…", path: "tarwin/decisions/mm/mm-116-completion-waiting-makes-the-completion-check-and-queue-1b4e01b1")
enum DecisionMM116CompletionWaitingMakesTheCompletionCheck1B4E01B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Completion waiting makes the completion check and queue insertion one wait-queue-locked decision through `prepareUnless`. Completion still stores its permanent done state before waking the queue; waiters that queued first are wake-owned, while waiters that observe completion first consume no sleeper slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Rechecking completion after enqueueing is not atomic: the producer can wake the new waiter before that recheck, producing both a scheduler wake and an immediate-complete result for one wait. The wait-queue lock is the common serialization point for insertion and wake ownership, so the exclusion predicate must be evaluated inside it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 842, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
