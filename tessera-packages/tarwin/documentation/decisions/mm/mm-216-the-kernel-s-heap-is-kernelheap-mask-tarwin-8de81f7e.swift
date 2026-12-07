import DocKit

/// DocKit conversion of `MM-216` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-216 — The kernel's heap is KernelHeap<Mask> (tarwin-mm/Sources/TarwinMM/KernelHeap.swift)…", path: "tarwin/decisions/mm/mm-216-the-kernel-s-heap-is-kernelheap-mask-tarwin-8de81f7e")
enum DecisionMM216TheKernelSHeapIsKernelheap8DE81F7E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's heap is `KernelHeap<Mask>` (`tarwin-mm/Sources/TarwinMM/KernelHeap.swift`): one extent of mapped kernel memory, divided by `KernelHeapShape` into the allocator's record tables, the small-object storage and the memory large allocations are placed in, behind one `InterruptMaskingSpinLock`. `KernelHeapShape(bytes:cpuCount:pageSize:objectBytes:)` derives every count: a quarter of the extent for allocations above 64 KiB, sixteen cache lines of sixteen objects per processor, and from the rest as much small storage as leaves room for one object record per `objectBytes` (default 128) of it, one charge and one weak-token record per sixteen objects and one slab record per 1 KiB. `KernelHeapHandle` is the copyable reference that conforms to kcore's `KernelAllocator`; each entry takes the lock for the allocator's work only, `release` and `free` run destruction outside it (MM-215), `allocate(size:alignment:type:flags:waitingOn:)` is the form that waits for reclamation when `flags` is `Sleepable` (MM-190), and `advanceQuarantine()` moves the quarantine one grace interval on: memory freed before the previous call becomes reusable, memory freed since waits for the next. `HeapArena` no longer refuses more than 4,096 slab records.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14 defines the entries and their rules but not how a kernel comes to have a heap; until now only tests constructed `TarwinKernelAllocator`, each with hand-counted tables. One lock is what the allocator's structure allows: the object table, the zones and the ledger are one state, and the per-CPU caches of section 14.4 shorten the path inside it rather than avoid it. Interrupts are masked while it is held because `AnyContext` entries are called from interrupt handlers. The record tables are sized for the worst case of their own storage (the smallest slab is 64 slots of 16 bytes, so 1 KiB per slab record) so that storage, not records, is what runs out; the price is real and stated: an object record is 112 bytes and a slab record 208, so at the default the tables take about as much memory as the small storage they describe. `objectBytes` lets a composition that knows its mix choose otherwise. The slab limit of 4,096 bounded the small heap at a few MiB and had no structural reason: ownership is a binary search and zone lookup an AVL tree (MM-134). The quarantine needs a clock the allocator does not have, so the heap exposes the step and the composition's timer calls it; two calls bound the time freed memory is held to between one and two intervals.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2653, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
