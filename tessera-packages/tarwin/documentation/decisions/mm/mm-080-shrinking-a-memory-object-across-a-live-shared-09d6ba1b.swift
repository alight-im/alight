import DocKit

/// DocKit conversion of `MM-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-080 — Shrinking a Memory object across a live Shared slice returns Busy; growing or shrinking…", path: "tarwin/decisions/mm/mm-080-shrinking-a-memory-object-across-a-live-shared-09d6ba1b")
enum DecisionMM080ShrinkingAMemoryObjectAcrossA09D6BA1B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shrinking a Memory object across a live Shared slice returns Busy; growing or shrinking outside all Shared slice windows remains allowed. CopyOnWrite snapshots do not prevent shrinking the source.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Shared slices are live windows into their parent, so truncating their backing would invalidate existing capabilities. Busy distinguishes that live ownership conflict from OutOfMemory and follows the same range-exact rule as mappings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 800, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
