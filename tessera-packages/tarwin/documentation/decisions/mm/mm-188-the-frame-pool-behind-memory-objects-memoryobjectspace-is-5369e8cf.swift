import DocKit

/// DocKit conversion of `MM-188` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-188 — The frame pool behind memory objects (MemoryObjectSpace) is a binary buddy allocator…", path: "tarwin/decisions/mm/mm-188-the-frame-pool-behind-memory-objects-memoryobjectspace-is-5369e8cf")
enum DecisionMM188TheFramePoolBehindMemoryObjects5369E8CF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The frame pool behind memory objects (`MemoryObjectSpace`) is a binary buddy allocator over its ordinary frames, with free blocks up to 2^18 frames, and places frames for transparent large pages. A fault carries a `LargePagePlacement`: the largest transparent kind of the architecture of at most 512 base pages whose aligned extent around the faulting address lies inside the mapping (2 MiB on x64 and aarch64; 2 MiB, else 64 KiB, on rv64). The first page made resident in such an extent takes a whole aligned free block out of the buddy lists as a reservation, and every later page of the extent gets the frame at its own offset in that block. A page whose extent has no reservation takes the free frame beside a resident neighbouring page when that keeps the extent aligned. Paths without a mapping in hand (commit, kernel writes, pins, private copies) use the largest extent aligned in the object's own page numbering that fits inside the object. Unused frames of a reservation stay counted as free memory: when the buddy lists are empty the oldest partially populated reservation is broken and its unused frames returned, and a reservation whose last frame in use is released returns to the buddy lists whole. Larger kinds (32 MiB, 1 GiB) arise when adjacent extents were placed in adjacent blocks; the pool does not reserve them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 requires anonymous memory and the file cache to use large pages transparently "when a mapping is aligned and fully populated", and the promotion proof additionally needs aligned consecutive frames. The pool was one last-in-first-out list, so an extent filled while anything else allocated, or refilled after a hole, never met that condition. The spec names no placement policy. Reservations give the condition by construction without moving pages; keeping their unused frames reclaimable means no allocation fails or waits because of them, so the §13.10 pressure accounting is unchanged. The 512-page cap bounds the work of breaking one reservation; a buddy order is one probe, so allocation and release cost the number of orders, not the amount of memory. §14.4 names the buddy discipline for the page allocator.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1697, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
