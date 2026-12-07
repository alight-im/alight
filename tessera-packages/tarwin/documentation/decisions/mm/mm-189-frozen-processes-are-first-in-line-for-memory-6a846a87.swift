import DocKit

/// DocKit conversion of `MM-189` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-189 — \"Frozen processes … are first in line for memory reclamation\" (§11.1) is a mark on the…", path: "tarwin/decisions/mm/mm-189-frozen-processes-are-first-in-line-for-memory-6a846a87")
enum DecisionMM189FrozenProcessesAreFirstInLine6A846A87 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "Frozen processes … are first in line for memory reclamation" (§11.1) is a mark on the frame, `reclaimFirst`, and one extra candidate list in `MemoryObjectSpaceIndex` beside the 256 access-age lists. `UserAddressSpace.setFrozen(_:objects:)` walks the mappings of the one address space and calls `MemoryObjectSpace.setReclaimFirst` for the pages they cover; the job layer calls it with `true` once `Job.freeze` has stopped the process's threads and with `false` at `Job.thaw`. A marked frame that is a compression candidate is linked in the first-in-line list instead of its age list. `compressionCandidate` and the compression phase of `reclaimStep` take from that list before any age list and do not apply the cold threshold to it. Any use of the frame (`touch`: a fault, a kernel read or write, an access note) and any newly allocated frame clears the mark, so a page that came back after the freeze is ordinary again; a copy the kernel makes without anyone using the page (unsharing frames for a cache-policy change) keeps the mark of the frame it replaces. A frame shared with another object is not a compression candidate and joins the list when the frozen process becomes its only owner. A page of an object that a running process maps as well is marked with the rest and leaves the line at that process's next recorded use; the object space keeps no per-object count of mapping address spaces to exclude it up front. Purging volatile objects still comes first, and the swap phase is unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec states the order and no mechanism. The mark is per frame because candidates are frames; a per-process queue would need the reclaimer to know processes, which `tarwin-mm` does not. Freezing costs one pass over that process's own mappings and resident pages, and reclamation then reads the head of one list, so neither grows with other processes' memory (`frozenProcessPagesAreReclaimedBeforeAnyOther` checks one candidate visit with 64 unrelated resident objects). Skipping the cold threshold is what "first in line" means: the process used its pages just before it was frozen, so by age they would be last. Clearing on use keeps a page the kernel or a sharer is actively using out of the line (safest first: no thrash on memory someone needs). Volatile memory stays ahead because discarding it costs nothing to anyone, frozen or not.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1698, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
