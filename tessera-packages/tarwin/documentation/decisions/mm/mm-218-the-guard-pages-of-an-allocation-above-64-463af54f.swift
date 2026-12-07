import DocKit

/// DocKit conversion of `MM-218` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-218 — The guard pages of an allocation above 64 KiB are unmapped pages when the composition…", path: "tarwin/decisions/mm/mm-218-the-guard-pages-of-an-allocation-above-64-463af54f")
enum DecisionMM218TheGuardPagesOfAnAllocation463AF54F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guard pages of an allocation above 64 KiB are unmapped pages when the composition gives the heap a `LargeMappingPlatform` (`tarwin-mm/Sources/TarwinMM/BuddySet.swift`; `largeMapping:` of `KernelHeap`, `TarwinKernelAllocator` and `mapping:` of `LargeObjectAllocator`): three C-convention functions, `expose`, `withdraw` and `settle`, over the composition's mapping of the range large allocations are placed in. Choices: (1) the allocator withdraws the whole range when it is constructed, exposes a payload when it allocates it and withdraws it when it is freed, so the only reachable pages of the range are live payloads: the guard page on either side, the alignment slack of an over-aligned allocation and every freed payload, quarantined or reusable, fault at the access. (2) Frames stay where they are; only reachability changes, so an extent reused for its type comes back over the same memory, zeroed after it is exposed. A free zeroes the payload before it is withdrawn, and on a tagged heap stores the next tag first. (3) `expose` and `withdraw` cannot fail: the composition maps the range with page leaves before the heap exists, so no change needs a table page. A range that is not whole pages is refused with a platform. (4) They run under the heap's lock with interrupts masked, so they must not wait for another processor: `withdraw` takes effect on the calling processor, and `KernelHeapHandle.advanceQuarantine()` calls `settle`, outside the lock, by whose return every earlier withdrawal holds on every processor. `expose` must hold on every processor at its return (no architecture keeps a translation it has to drop for that; one that may remember an absent translation settles it there or in its fault path). (5) Without a platform the allocator behaves as before (guard bytes zeroed and checked by `guardsValidate`), which is for hosts and tests; with one `guardsValidate` answers for ownership only, since the guards can be neither written nor read. Cost: one platform call per allocation and per free, independent of what is live (`largeMappingCostsOneChangePerAllocationAndFreeAtScale`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.4 says allocations above 64 KiB "are mapped individually with guard pages" and section 14.3 that the allocator traps on use-after-free; neither says how the allocator reaches the kernel's mapping. `KernelHeap` required its whole extent mapped read-write and had no callback through which a page could be unmapped, so a write past a large allocation landed in mapped memory and was found, if at all, at the next validation. A stale translation on another processor between a free and the next `settle` delays a trap and endangers nothing: the memory is quarantined and is only ever served to the same type again, which is what the heap without a platform gives throughout. Waiting for other processors inside the lock would deadlock with one that waits for the lock with interrupts masked.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2662, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
