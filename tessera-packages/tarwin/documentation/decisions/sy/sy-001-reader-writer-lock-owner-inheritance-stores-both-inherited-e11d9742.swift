import DocKit

/// DocKit conversion of `SY-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-001 — Reader-writer-lock owner inheritance stores both inherited precedence and the…", path: "tarwin/decisions/sy/sy-001-reader-writer-lock-owner-inheritance-stores-both-inherited-e11d9742")
enum DecisionSY001ReaderWriterLockOwnerInheritanceStoresE11D9742 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reader-writer-lock owner inheritance stores both inherited precedence and the inheriting waiter's scheduling context. Cancelling or timing out a waiter recomputes inheritance from the remaining waiters; the scheduler obtains owner snapshots through the lock rather than estimating state externally.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 requires priority inheritance but not its revocation representation. Inheritance is temporary by nature: if a cancelled waiter's boost survives, an unrelated owner can remain elevated indefinitely. Snapshots preserve the fixed-storage, no-allocation boundary while letting the scheduler apply the recomputation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 652, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The identifier SY-001 appears 2 times in the markdown ledger; this is occurrence 2 in source order, preserved as a distinct row.
        """#)
    }
}
