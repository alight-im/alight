import DocKit

/// DocKit conversion of `SY-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-034 — Edge-queue wake completion is two edges: removal from the FIFO by the publisher, then owner-side consumeWake.", path: "tarwin/decisions/sy/sy-034-edge-queue-wake-completion-is-two-edges-removal-b1d4b505")
enum DecisionSY034EdgeQueueWakeCompletionIsTwoB1D4B505 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Edge-queue wake completion is two edges: removal from the FIFO by the publisher, then owner-side `consumeWake`. A woken fixed slot is not free storage between those edges; only consumption publishes it for re-arming, repeated consumption is `.alreadyConsumed`, and a late timeout or cancellation may observe `.alreadyWoken` only until consumption. `ThreadParker.consumeWake` composes that edge with the exactly-once unpark-token consume.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 names blocking queues but does not define when waiter storage may be reused. Reusing it at publisher removal lets a capacity-constrained queue erase completion evidence before the woken owner or a losing timer observes it, making the same ticket both woken and stale. Holding the slot until owner consumption is the fixed-storage equivalent of a stack waiter remaining owned by the thread that was asleep; it costs no allocation and preserves exact notification accounting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3029, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
