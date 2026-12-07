import DocKit

/// DocKit conversion of `MM-225` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-225 — Section 13.6 requires coldness aging and background recompression, and MM-224 gives the…", path: "tarwin/decisions/mm/mm-225-section-13-6-requires-coldness-aging-and-background-174625f5")
enum DecisionMM225Section136RequiresColdnessAging174625F5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 13.6 requires coldness aging and background recompression, and MM-224 gives the pressure thread a periodic `kick` for pressure readings, but neither section says how often compressed memory ages or what carries the timer into the memory lock. The pressure thread has a second notice, `KernelMemoryPressure.kickAgingEpoch`, for the composition's compressed-memory aging timer. Each notice increments a count from any context; a step atomically consumes one pending epoch, takes the memory lock once, runs `MemoryComposition.ageMemoryColdness` and then at most one `backgroundCompactionStep(coldThreshold:)` with the composition's threshold, and carries the resulting footprint changes. The step reports `aged` and the compaction outcome. Ordinary pressure notices use `kick` and never age memory, so allocations, process changes and threshold crossings do not make time appear to pass. Multiple aging notices coalesce only to the count that arrived: each one is consumed by one step, and `maintenancePending` keeps the thread from sleeping while a count remains.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6's compressor cannot run without a clock owner, and the pressure thread is the kernel thread MM-224 already gives memory maintenance. A count rather than a boolean preserves every timer tick without making the timer wait; consuming one epoch in a step keeps the work bounded, and one compaction step at a time is the bound of MM-179. Tests: `PressureTests.testAnAgingEpochRecompressesAColdReclaimPathBlock` proves an ordinary step does not age, an aging epoch does, the reclaim-path LZ4 block becomes zstd and the bytes read back unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2669, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
