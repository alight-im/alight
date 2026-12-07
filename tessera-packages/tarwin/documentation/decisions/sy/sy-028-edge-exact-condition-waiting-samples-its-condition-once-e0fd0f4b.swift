import DocKit

/// DocKit conversion of `SY-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-028 — Edge-exact condition waiting samples its condition once before private insertion and…", path: "tarwin/decisions/sy/sy-028-edge-exact-condition-waiting-samples-its-condition-once-e0fd0f4b")
enum DecisionSY028EdgeExactConditionWaitingSamplesItsE0FD0F4B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Edge-exact condition waiting samples its condition once before private insertion and once after insertion but before the scheduler block is committed. A satisfying second sample retracts the insertion without synthesizing a block/ready pair. Once queued, the queue gate is the exactly-once linearization among wake, timeout and cancellation; wake stores the publication snapshot in the ticket slot before readying it, and a later resample or clear is never completion evidence. Bit-interest matching wakes leave nonmatching waiters queued in FIFO order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 requires blocking until a condition but does not define the race produced when condition publication and queue insertion cross two synchronization domains. The two-sample/private-retraction rule closes stale-sample compositions without making the producer serialize its data lock with the wait queue. Freezing the satisfying word is necessary because a condition can change again before the scheduler resumes the woken thread.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2982, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
