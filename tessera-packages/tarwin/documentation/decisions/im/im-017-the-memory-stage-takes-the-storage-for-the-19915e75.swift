import DocKit

/// DocKit conversion of `IM-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-017 — The memory stage takes the storage for the memory manager's boot-time tables (the page…", path: "tarwin/decisions/im/im-017-the-memory-stage-takes-the-storage-for-the-19915e75")
enum DecisionIM017TheMemoryStageTakesTheStorage19915E75 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory stage takes the storage for the memory manager's boot-time tables (the page allocator's leaves and assignments, the kernel-region table, the kernel-stack table and the manager's view of the memory map) from the page-aligned tail of the largest usable extent of the TBIB memory map, before the allocator sees that extent, and reaches it through the direct map. It refuses the boot when a usable entry overlaps the kernel image, the TBIB block, the memory map or the boot set, and never hands out the frame at physical address zero. Every leaf serves ordinary allocation, shared over the processors in address order; no leaf is set aside as contiguous reserve until a composed device needs one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 and §13.14 give the allocator and the regions but not where their own tables live before any allocator exists. Sizing them from the map keeps the image's reserved storage independent of installed memory; the largest extent is the one that loses least. The boot chain's placements are the kernel's only copy of its own image and handoff, so a map that calls them usable is refused rather than trusted. A null frame address could not be told from a failed allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2260, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
