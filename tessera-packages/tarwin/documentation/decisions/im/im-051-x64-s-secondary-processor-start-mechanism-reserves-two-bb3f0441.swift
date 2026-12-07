import DocKit

/// DocKit conversion of `IM-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-051 — x64's secondary-processor start mechanism reserves two frames of physical memory before…", path: "tarwin/decisions/im/im-051-x64-s-secondary-processor-start-mechanism-reserves-two-bb3f0441")
enum DecisionIM051X64SSecondaryProcessorStartMechanismBB3F0441 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64's secondary-processor start mechanism reserves two frames of physical memory before anything else is sized: the real-mode trampoline page below 1 MiB, because the startup IPI vectors a page there, and the secondary page-table root below 4 GiB, because the trampoline's 32-bit transition writes the root through a legacy CR3 load. Each reservation is the last aligned frame of a usable extent ending at or below its limit, so excising it from the map only ever shortens an extent at its end; the donor accounting, the metadata carve-out and the entries handed to the page allocator clip identically. Where one frame is low enough to serve both, the trampoline keeps it and the root is the frame below it in the same extent. A machine without either frame degrades to its boot processor: the fields stay zero, enumeration finds one processor, and no start is ever attempted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires starting the processors firmware describes where the machine permits it, and IM-039 sets the degradation to the boot processor for what cannot be started. The spec does not say where the trampoline and transition tables live; below-1-MiB and below-4-GiB are the architecture's constraints (the trampoline template validates them), and end-of-extent excision is the one clipping the memory stage can apply uniformly without splitting an extent into two entries the map format would then carry.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Allocating the frames from the buddy after it exists (rejected: nothing below 1 MiB or 4 GiB is guaranteed free by then, and the buddy has no address-constrained allocation); splitting extents around the reserved frames (rejected: the TBIB-derived map format carries one base and length per entry, and reserving at the end avoids the split entirely); requiring tarboot to reserve them in the map it hands over (rejected: the map's kinds are Appendix A's contract, and the kernel choosing its own mechanism frames keeps the contract narrow).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2294, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
