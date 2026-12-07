import DocKit

/// DocKit conversion of `NET-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-117 — The NetWorker accept queue is sized once at connection-table capacity and does not…", path: "tarwin/decisions/net/net-117-the-networker-accept-queue-is-sized-once-at-24d1dab2")
enum DecisionNET117TheNetworkerAcceptQueueIsSized24D1DAB2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The NetWorker accept queue is sized once at connection-table capacity and does not grow: every promoted but unaccepted stream occupies one connection-table slot until it is accepted or reset, so table capacity is the exact worst-case promotion memory. A fixed queue refuses beyond capacity without losing order in its standalone form, while the worker's capacity invariant makes overflow impossible rather than lazily allocating under peer pressure. Loopback reinjection drains through a head cursor in arrival order and clears the queue after the pass, so a burst costs the frames drained rather than quadratic array-head shifting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-096's owner-memory direction requires fixed network queue shapes before conversion, and the performance rule forbids service cost controlled by unrelated backlog. Listener backlogs bounded admission but did not bound the aggregate accept queue as storage: peer pressure could still grow that memory lazily before the owner-supplied conversion. Sizing aggregate promotion memory by the connection table makes the worst case explicit, while the head cursor keeps loopback service proportional to the frames actually drained. Tests: `AcceptQueueTests`, `NetPumpLoopbackTests` and `NetPumpBenchmarkTests.testLoopbackDrainCostScalesWithFramesDrained`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3122, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
