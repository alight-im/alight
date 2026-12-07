import DocKit

/// DocKit conversion of `SY-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-005 — Reader-writer-lock waiters use two kind-specific intrusive FIFO chains through the same…", path: "tarwin/decisions/sy/sy-005-reader-writer-lock-waiters-use-two-kind-specific-b081b970")
enum DecisionSY005ReaderWriterLockWaitersUseTwoB081B970 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reader-writer-lock waiters use two kind-specific intrusive FIFO chains through the same link fields, with inactive slots threaded on a free chain. Writer preference grants the writer-chain head before any reader; reader grants preserve reader-chain order. Cancellation and handoff unlink exactly one node, and a waiter slot whose serial reaches its terminal value is retired rather than reused. Inactive reader-owner slots are likewise threaded rather than searched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 requires writer preference and priority inheritance but does not define queue representation. Slot-index order is not arrival order after cancellation makes an earlier slot reusable, so scanning slots can overtake an older writer; intrusive FIFO chains preserve bounded fixed storage while making the grant order explicit and keeping queue mutation independent of the capacity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 849, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
