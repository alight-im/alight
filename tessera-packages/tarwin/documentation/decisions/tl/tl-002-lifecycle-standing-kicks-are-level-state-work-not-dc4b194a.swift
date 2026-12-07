import DocKit

/// DocKit conversion of `TL-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TL-002 — Lifecycle standing kicks are level-state work, not events: an any-context kick sets one…", path: "tarwin/decisions/tl/tl-002-lifecycle-standing-kicks-are-level-state-work-not-dc4b194a")
enum DecisionTL002LifecycleStandingKicksAreLevelStateDC4B194A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle standing kicks are level-state work, not events: an any-context kick sets one per-record queued bit and links the fixed record into an intrusive chain, while a bounded sleepable worker rereads the current standing from `KernelTaskSpace` and only then applies pressure, frozen-memory and scheduler/I/O projections. A queued bit survives record recycling until its chain entry is popped, so teardown never requires a removal scan and a stale pop either finds no live process or harmlessly rereads the next occupant's current standing. Address-space footprint reports use a parallel AVL index keyed by tarwin-mm's generationed address-space name; tarwin-mm and external GPU/kernel terms are added with saturation before pressure and job accounting publication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 11.1 lets kicks run under the job-tree lock and section 11.5 makes teardown exact, but neither says how sleepable freeze/thaw memory work or footprint fan-out reaches the task space. Collapsing kicks is exact because standing is already level state; a bounded drain keeps worker latency proportional to live work rather than system population. The second index is required because memory reports address spaces, not process KOIDs, and scanning process records would violate the repository scaling rule. Tests: `LifecycleIndexTests.testAddressIndexFindsGenerationedMapsAndNoStranger`, `testRecyclingKeepsAnUndrainedStandingSlotEntryExactlyOnce`; benchmark remains `testKoidLookupBenchmarkWithLargeUnrelatedPopulation`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2967, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
