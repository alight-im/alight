import DocKit

/// DocKit conversion of `TL-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TL-006 — Lifecycle process teardown keeps the fixed record in retired state until both pressure…", path: "tarwin/decisions/tl/tl-006-lifecycle-process-teardown-keeps-the-fixed-record-in-feb2a1de")
enum DecisionTL006LifecycleProcessTeardownKeepsTheFixedFEB2A1DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle process teardown keeps the fixed record in retired state until both pressure retirement and the exact address-space teardown completion have arrived. The address node moves from the footprint-report index keyed by the generationed map name to a second fixed AVL index keyed by the memory-manager slot before release is queued; `addressSpaceReleased` therefore resolves the process in logarithmic work with no scan, and generation waiting uses a monotonically incremented lifecycle word rather than spinning. `LifecycleMachine` conditionally implements `MemoryPressureHost`: its jetsam termination accepts termination for the exact live generation, waits for pressure retirement, runs memory settlement, and returns only after that generation's memory teardown completed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 11.5 makes memory release part of process termination while `MemoryPressureHost.terminateForMemory` separately requires jetsam not to report success before memory is gone; neither says how the asynchronous memory-manager completion is tied back to the process generation. A second index is required because completion names a memory slot rather than an address-space name, and holding the record until both halves finish prevents slot recycling from making teardown completion ambiguous. A permanent inability to revoke translations is machine integrity failure; the host cannot honestly report teardown in that case. Tests: `LifecycleIndexTests.testRetirementWaitsForMemoryTeardownCompletion`, `testMemoryCompletionBeforeRetirementDoesNotRecycleEarly`; benchmark: `testTeardownCompletionBenchmarkWithLargeUnrelatedPopulation`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3031, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
