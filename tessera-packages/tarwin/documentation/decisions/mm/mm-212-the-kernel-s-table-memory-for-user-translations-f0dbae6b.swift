import DocKit

/// DocKit conversion of `MM-212` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-212 — The kernel's table memory for user translations is DirectMapTableMemory…", path: "tarwin/decisions/mm/mm-212-the-kernel-s-table-memory-for-user-translations-f0dbae6b")
enum DecisionMM212TheKernelSTableMemoryForF0DBAE6B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's table memory for user translations is `DirectMapTableMemory` (`tarwin-mm/Sources/TarwinMM/DirectMapTableMemory.swift`): entries are read and written at a frame's direct-map address, and three things are its parameters, not its code: where table frames come from (`TableFrameSource`, which a buddy `PageArena` is), what performs a store (`TableEntryWriter`) and what removes cached translations (`TranslationInvalidator`). A frame outside the direct-mapped range is never read, written or kept: a load of it is an invalid entry, a store to it fails, and a frame the source hands out there goes straight back. A new table is cleared through the writer before any entry names it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.1 keeps table edits live and section 25.2.1 routes page-table stores through the gated writer where the architecture has one; MM-202 left the stores to "the composition". Making the writer a parameter lets one implementation serve a machine with a gated writer and one without, and lets the tests and the probe run the same loads and stores the kernel does. Failing closed on a frame outside the direct map means a corrupt table entry cannot turn a walk into a read of arbitrary kernel memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2638, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
