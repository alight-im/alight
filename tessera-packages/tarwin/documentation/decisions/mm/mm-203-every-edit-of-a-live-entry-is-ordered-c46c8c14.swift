import DocKit

/// DocKit conversion of `MM-203` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-203 — Every edit of a live entry is ordered by what it replaces: an invalid entry is stored…", path: "tarwin/decisions/mm/mm-203-every-edit-of-a-live-entry-is-ordered-c46c8c14")
enum DecisionMM203EveryEditOfALiveEntryC46C8C14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every edit of a live entry is ordered by what it replaces: an invalid entry is stored over, followed by an invalidation only where the format says invalid entries may be cached; an entry made invalid is invalidated before anything else is stored there; a change of rights alone is stored and then invalidated; any other replacement of a valid entry, and every replacement of a table by a leaf or a leaf by a table, is break, invalidate, make. A table page is released only after the invalidation that covers walks through it, and a new table is filled before the entry that makes it reachable is stored. A range edit batches its in-place changes into one invalidation of their hull.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.2 requires break-before-make on aarch64 and invalidation before a frame is reused. One order that holds on all three architectures needs no per-architecture walker; the format answers only whether a given replacement needs the break, by asking the architecture package's own live-edit rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1712, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
