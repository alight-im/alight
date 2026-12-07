import DocKit

/// DocKit conversion of `GP-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-055 — The word of a fence's timeline value is pinned in the memory manager by FenceWordPins…", path: "tarwin/decisions/gp/gp-055-the-word-of-a-fence-s-timeline-value-0caec257")
enum DecisionGP055TheWordOfAFenceS0CAEC257 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The word of a fence's timeline value is pinned in the memory manager by `FenceWordPins` (`tarwin-gpu/gpu-memory`, `TarwinGPUMemory`), which is what a composing kernel answers `FenceCallMachine.pinFenceWord` and `unpinFenceWord` with. `pin(koid:offset:memory:)` runs in the memory composition's serialization: it finds the object bound to the Memory object's KOID, makes the word's page resident through `MemoryComposition.pinObject` (restoring a compressed or swapped page, filling a hole, copying a frame shared copy-on-write so the frame is the object's own) and pins that frame, then answers the word's address in the kernel's mapping of frame memory. The pin, not the handle the driver named, keeps the page: the object cannot decommit, compress, swap, move or free it, and an object whose last handle closes is destroyed only after the pin is drained. Several fences may use words of one page; each holds it. Refused with status 1 (InvalidArgument): an offset that is not a multiple of eight or not inside the object, an object that cannot be written (sealed, or a view of sealed pages), device or firmware memory (a physical object), and a page whose frame is a file cache's. Refused with status 30 (OutOfMemory): no free pin slot, or the page cannot be made resident now. `release(_:)` is callable in any context: it marks the pin with one compare-exchange and pushes it on a lock-free list, and the memory worker's `drain(memory:)` takes the whole list and unpins; `needsDrain` is what the kernel wakes the worker on. A pin's name carries its slot and the slot's use count, so a name released twice, or after its slot was used again, changes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.2 says a fence's value is in memory visible to CPUs and devices and nothing about how the kernel keeps writing it safely. A kernel that wrote through the driver's mapping would fault or write a page that had been decommitted, compressed or given to another object; pinning the frame is the one state of the memory manager in which the address stays the word. Copying a copy-on-write frame first keeps a signal out of a clone taken before the fence. A file's cache pages are refused because the frame belongs to the file cache, which may write it back and evict it under rules the pin does not hold. A fence is destroyed wherever its last reference is dropped, including under spin locks, where the memory worker's state may not be touched; deferring the unpin costs a page staying resident until the worker next runs and nothing else. Device memory is refused because an aperture stops answering when its device is removed or reset, and the kernel's store of a signal would then fault or be lost; the word is ordinary memory, which a device reaches by DMA.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2641, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
