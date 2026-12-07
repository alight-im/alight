import DocKit

/// DocKit conversion of `IM-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-019 — KernelBootTables takes table pages from its fixed pool first and then from frames the…", path: "tarwin/decisions/im/im-019-kernelboottables-takes-table-pages-from-its-fixed-pool-7b840438")
enum DecisionIM019KernelboottablesTakesTablePagesFromIts7B840438 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelBootTables` takes table pages from its fixed pool first and then from frames the caller supplies, which it reaches only through the direct map named once by `reachFrames` and zeroes before linking; a frame that is null, unaligned, outside the direct map or inside the pool is refused. `tarwin-image-stage` publishes the memory map tarboot would: the staging pages and the kernel's placement reserved, the block and the map as boot information, the boot set as itself, the rest of `--ram` usable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The image's pool is sized for the image and the direct map (§7.5); mappings made after the allocator exists must not be bounded by it. A staged boot that called the kernel's own pages usable would let the allocator hand them out, which the real handoff never does.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2262, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
