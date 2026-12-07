import DocKit

/// DocKit conversion of `IM-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-037 — The kernel heap is tarwin-mm's KernelHeap (MM-216) over one extent at the start of the…", path: "tarwin/decisions/im/im-037-the-kernel-heap-is-tarwin-mm-s-kernelheap-072a0a10")
enum DecisionIM037TheKernelHeapIsTarwinMm072A0A10 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel heap is `tarwin-mm`'s `KernelHeap` (MM-216) over one extent at the start of the allocator range, a sixteenth of usable memory within 4 MiB to 512 MiB, which the heap's own shape divides into records, small-object storage and the large range; the heap value and the architecture port's view of the large range sit in separate pages before it, guard pages around both. The whole extent is mapped in page leaves, and the large range is handed to the memory package's port (MM-218, MM-219), so only live payloads of allocations above 64 KiB are reachable. The port stores leaves through an entry of the composition that writes the table frame in the direct map, and on x64 and rv64 gets a carrier that removes cached translations on the one processor that runs, where secondary processors will join. The quarantine thread advances the heap once per 100 ms while a free is still owed its two advances, and stops the kernel when the port reports a change the tables or the processor refused. This replaces the layout and sizes of IM-033 and the heap serialization of IM-034; the interval, the idle sleep and the sleepable retries of IM-034 stand.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4 requires guard pages around allocations above 64 KiB; IM-033 mapped the large region whole because the allocator then kept guards as canaries (MM-044). The heap now carries its own lock, with interrupts masked, and its own quarantine batches, so the composition keeps only the time. Two advances are what releases a free: the first freezes it into a batch and the second completes that batch. A refused leaf change leaves a guard page or freed payload reachable, which §14.4 forbids, so it is fatal instead of counted. The stack-depth check needs every indirect call to name a target in the image, hence a composition entry for the leaf store instead of the port's built-in direct store.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2280, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
