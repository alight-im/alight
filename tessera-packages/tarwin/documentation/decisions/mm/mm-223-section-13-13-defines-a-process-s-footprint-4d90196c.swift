import DocKit

/// DocKit conversion of `MM-223` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-223 — Section 13.13 defines a process's footprint and section 13.10 rule 4 limits it, but…", path: "tarwin/decisions/mm/mm-223-section-13-13-defines-a-process-s-footprint-4d90196c")
enum DecisionMM223Section1313DefinesAProcess4D90196C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 13.13 defines a process's footprint and section 13.10 rule 4 limits it, but neither says how a kernel knows it; `UserAddressSpace.processFootprint` walks every page a process maps, which no kernel may do on each fault. `TarwinMemoryKernel` keeps the memory terms (resident private pages and compressed memory at stored size) of every address space as a stored sum. (a) `MemoryObjectSpace` remembers for each backing page what the sums currently charge for it (a resident private frame, or a compressed size) and, whenever the page's state changes (a frame given or taken, a frame's owner count changing, compression, decompression, recompression, swap, a file lease), queues the page only if what it now is differs from what is charged. A page is resident private exactly as in `claimPrivateResidentPageForFootprint`: its object's own page, not a file page, not swapped, in a frame nobody else references. (b) `KernelMemorySpace.serialized` drains the queue before the memory lock is released: for each changed page it reaches, through the object-to-mapping index of MM-221 (the owner object and every shared slice over the page), the address spaces that map the page and changes each one's sum once, however many mappings of it cover the page. (c) Mapping and unmapping change the sum by the charged pages of the range that no other mapping of the same address space covers; `MemoryCallContext.mappingAdded` and `mappingRemoved` therefore carry the object offset and are called while the mapping is not in the address space (before it is placed, after it is removed; `unmapRange`'s closure moved accordingly). An object with no charged page (kept per object slot) costs nothing to map or unmap; otherwise the cost is the range's pages. (d) Changed sums are reported through `KernelMemorySpace.takeFootprintChanges` and, after each Memory call, `MemoryCallMachine.memoryFootprintChanged(slot:addressSpace:bytes:)` (default: nothing), in order for one address space; the machine adds the GPU and kernel-memory terms, which other packages own (GP-059), and states the sum where jetsam and the job ledger read it. `footprintBytes(ofAddressSpace:)` reads one sum. (e) Differences from the walk, both recorded rather than hidden: a compressed block that a private copy still shares with its origin is charged through each object holding it (the walk charges it once for a process), until either side is written; and an address space changed without the Memory-call hooks (code that calls `UserAddressSpace.unmapRange` or `MemoryComposition` directly) is not seen, so a composing kernel routes mapping changes through `noteMapping`/`noteUnmapping`. Swapped pages and frames shared between objects are in nobody's footprint, as in the walk.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.13 says the footprint "is what jetsam limits and what LibTessera reports", and AGENTS.md requires an operation to read a stored summary rather than scan: the sum makes the footprint O(1) to read and each change cost the address spaces that map the changed page. Per-space sums with a coverage check were chosen over per-(object, address space) counts because a page reached through an object and a slice of it must count once. Tests `tarwin-mm/memory-kernel/Tests/TarwinMemoryKernelTests/FootprintTests.swift` (parity with `processFootprint` after every step of random creates, writes, shared and private mappings, slices, faults, partial unmaps, decommits, reclamation and closes; a page mapped twice or through a slice counts once; a shared frame is nobody's until a write copies it; compressed size; reports to the machine; an ended process); `MemorySpaceBenchmarkTests.swift` (a fault, a decommit and two footprint reads with 1,024 against 16,384 resident pages; cost for each of 1,024 address spaces mapping the object)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2667, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
