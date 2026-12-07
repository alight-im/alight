import DocKit

/// DocKit conversion of `IM-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-033 — The kernel heap's backing is taken from the start of the separately randomized…", path: "tarwin/decisions/im/im-033-the-kernel-heap-s-backing-is-taken-from-8baea0a5")
enum DecisionIM033TheKernelHeapSBackingIs8BAEA0A5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel heap's backing is taken from the start of the separately randomized allocator range, in this order, each part between unmapped guard pages: the allocator's records, the small-object arena, the large-object region. The small arena is one sixty-fourth of usable memory within 1 MiB to 16 MiB, the large region one thirty-second within 1 MiB to 256 MiB; all of it is mapped on frames from the page allocator when the heap is established. Device-register mappings keep coming down from the end of the range and never pass the heap's end.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4 sizes regions at boot and §7.6 randomizes the allocator's regions, but neither states sizes or placement. `tarwin-mm`'s allocator takes fixed backing and indexes at most 4096 slabs in one small arena, which 16 MiB exceeds for every size class; records are kept apart from object memory so no object overrun reaches them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2276, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
