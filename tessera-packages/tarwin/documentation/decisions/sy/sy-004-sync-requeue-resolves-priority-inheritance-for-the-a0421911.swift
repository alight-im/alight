import DocKit

/// DocKit conversion of `SY-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-004 — Sync.requeue resolves priority inheritance for the destination before moving waiters.", path: "tarwin/decisions/sy/sy-004-sync-requeue-resolves-priority-inheritance-for-the-a0421911")
enum DecisionSY004SyncRequeueResolvesPriorityInheritanceForA0421911 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Sync.requeue` resolves priority inheritance for the destination before moving waiters. The destination word is read once through its pin, rejected as PI if it is not a live unchanging 32-bit word, and only then supplies `newOwner` to `AddressQueue.requeue`; ordinary, non-32-bit or changing words move waiters without donation. Timeout, cancellation and wake still use the queue's existing owner-carrying events.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 applies priority inheritance to a waiter while it remains blocked; moving the waiter from a condition word to a PI mutex word must not silently drop that propagation. The syscall has no caller-supplied expected destination value, so double-reading validation is the natural fail-closed boundary without inventing a new word layout or syscall argument.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 848, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
