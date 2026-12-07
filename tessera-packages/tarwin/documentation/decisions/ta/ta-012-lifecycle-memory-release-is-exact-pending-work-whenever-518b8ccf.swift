import DocKit

/// DocKit conversion of `TA-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-012 — Lifecycle memory release is exact pending work whenever the process record still owns…", path: "tarwin/decisions/ta/ta-012-lifecycle-memory-release-is-exact-pending-work-whenever-518b8ccf")
enum DecisionTA012LifecycleMemoryReleaseIsExactPending518B8CCF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle memory release is exact pending work whenever the process record still owns `hasMap`; it is not complete merely because no release is queued. Retirement and terminal publication never recycle a generation while that ownership remains, even if the memory manager refused the initial release edge. `releaseMemory` may be retried for the same retired generation, moving only the teardown-completion index when the live-map index was already rolled back, and jetsam's memory-wait loop retries before every memory settle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.5 teardown is exact only if the dead process continues to own its address space until the memory manager completes it. Treating a refused release as completion recycled the fixed record and koid generation while user memory was still alive, losing death attribution and making a later completion unaccountable. Pinning the generation and allowing same-generation retry preserves the ownership edge without claiming success for work that never entered the memory manager. Test: `LifecycleIndexTests.testUnqueuedMemoryTeardownKeepsRetiredGenerationOwned`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 153, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
