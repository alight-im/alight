import DocKit

/// DocKit conversion of `TA-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-013 — A refused lifecycle memory-release edge joins a generationed intrusive retry chain…", path: "tarwin/decisions/ta/ta-013-a-refused-lifecycle-memory-release-edge-joins-a-e174f3e7")
enum DecisionTA013ARefusedLifecycleMemoryReleaseEdgeE174F3E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A refused lifecycle memory-release edge joins a generationed intrusive retry chain before the termination path completes. The bounded worker detaches the present FIFO chain before retrying it, so a refusal requeued for a later round cannot consume the rest of that pass or starve processes already queued behind it; entries beyond the caller's bound are restored ahead of newly queued work in constant time. An entry is valid only while the same generation still owns its map without queued memory-manager teardown, and chain state survives recycling solely so a satisfied edge can be discarded without a removal scan.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TA-012 made unqueued teardown exact pending work but left ordinary exits, kills and crashes without a bounded edge that would retry it; only the jetsam wait loop retried. Because termination is any-context and memory settlement is sleepable, the termination path cannot wait or scan all records. Level-state retry work is exact here: either ordering with an independent successful retry is safe because the generationed record then fails the unqueued-ownership validation, while a still-refused generation remains impossible to recycle. Tests: `LifecycleIndexTests.testMemoryReleaseRetryDrainIsBoundedAndDoesNotStarveQueuedWork`, `testMemoryReleaseRetryCannotBeReattributedToRecycledGeneration`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 152, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
