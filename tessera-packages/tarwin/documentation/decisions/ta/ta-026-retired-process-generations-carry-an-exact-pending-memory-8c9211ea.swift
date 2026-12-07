import DocKit

/// DocKit conversion of `TA-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-026 — Retired process generations carry an exact pending-memory-teardown count in the lifecycle registry.", path: "tarwin/decisions/ta/ta-026-retired-process-generations-carry-an-exact-pending-memory-8c9211ea")
enum DecisionTA026RetiredProcessGenerationsCarryAnExact8C9211EA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Retired process generations carry an exact pending-memory-teardown count in the lifecycle registry. Retirement sets a per-record pending bit and increments the count before the retired state can be visible to a completion; the memory-completion edge clears both only when that bit names the generation. The lifecycle worker treats a nonzero count as remaining work independently of the memory-release retry chain, so `runUntilIdle` cannot report idle while a dead generation still owns address-space memory merely because its release was queued successfully. Completion-before-retirement carries no count, and the later retirement observes that the map is already gone rather than decrementing accounting it never added.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TA-024 made end-of-round drain-chain state exact, but a teardown accepted by the memory manager occupies no retry chain. Its completion can still require later memory-settle rounds, and until it arrives the dead generation owns memory lifecycle is required to keep attributed. Without a constant-time pending edge the worker could quiesce after one settle pass even though lifecycle cleanup was incomplete. Tests: `LifecycleIndexTests.testRetiredMemoryTeardownIsVisibleUntilCompletion`, `testMemoryCompletionBeforeRetirementDoesNotRecycleEarly`, `LifecycleWorkerTests.testQueuedMemoryTeardownKeepsWorkerBusyUntilCompletion`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 27, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
