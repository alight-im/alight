import DocKit

/// DocKit conversion of `MM-185` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-185 — The allocator object table indexes live objects by pointer through hash chains threaded…", path: "tarwin/decisions/mm/mm-185-the-allocator-object-table-indexes-live-objects-by-f3a3dc54")
enum DecisionMM185TheAllocatorObjectTableIndexesLiveF3A3DC54 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The allocator object table indexes live objects by pointer through hash chains threaded in its fixed slots, with a free list for unused slots; a destroyed counted object still held by weak references leaves the pointer index at once and keeps only its slot and generation. The job memory ledger removes a job by closing the gap in its probe run (backward shift) instead of leaving a tombstone.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.1 entry points and §14.5 job charging run for the life of the system. With tombstones that never cleared, every slot was eventually a tombstone, so each allocation and each lookup of an absent pointer or job walked the whole table. Both indexes now cost the load factor regardless of how many objects or jobs have come and gone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1694, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
