import DocKit

/// DocKit conversion of `MM-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-113 — MemoryComposition may be initialized with one caller-pinned backing-provider set…", path: "tarwin/decisions/mm/mm-113-memorycomposition-may-be-initialized-with-one-caller-8ae43d86")
enum DecisionMM113MemorycompositionMayBeInitializedWithOne8AE43D86 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MemoryComposition may be initialized with one caller-pinned backing-provider set covering the compressed pool, swap ledger/key and backing store, scratch, match table, and optional file pager. Clone, slice, resize, destroy, commit, read, write, decommit, fault resolution, DMA pin and pressure-reclaim composition operations all dispatch through that same set; absent providers retain fail-closed behavior rather than mixing ownership. The combined decommit path validates compressed and swap references before acquiring exclusive file leases, zeroing shared file pages, and releasing every backing reference exactly once.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Backing representations are substitutable for the same logical page, so operation-specific subsets can leak or double-retire compressed blocks and swap slots or choose a pager-only path that cannot understand private compressed copies. One composition-owned provider set keeps ownership centralized while leaving allocation and the backing store outside the allocator-free object space.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 832, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
