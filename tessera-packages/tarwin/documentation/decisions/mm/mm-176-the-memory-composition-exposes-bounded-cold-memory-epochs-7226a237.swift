import DocKit

/// DocKit conversion of `MM-176` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-176 — The memory composition exposes bounded cold-memory epochs and background-compaction…", path: "tarwin/decisions/mm/mm-176-the-memory-composition-exposes-bounded-cold-memory-epochs-7226a237")
enum DecisionMM176TheMemoryCompositionExposesBoundedCold7226A237 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory composition exposes bounded cold-memory epochs and background-compaction steps explicitly: one epoch ages resident compression candidates and compressed blocks together, and one compaction step converts at most one cold LZ4 block to zstd level 1 through pinned backing-provider scratch. `noCandidate` is idle work rather than failure, while a selected conversion that cannot complete leaves the original compressed block published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 requires a background compactor for long-unused compressed pages but does not define its synchronization quantum. Aging and converting exactly one bounded item per step preserves kernel preemptibility and avoids holding the memory serialization for work proportional to compressed-pool or object history; keeping both aging sides in one composition operation prevents resident and compressed coldness from drifting into different clocks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1551, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
