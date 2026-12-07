import DocKit

/// Conceptual subsystem page for sparse multi-extent guest physical memory
/// ownership in Tarwin's hypervisor kernel.
@DocPage(title: "Tarwin guest physical address spaces", path: "tarwin/hv/guest-address-spaces")
enum TarwinGuestAddressSpaces {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The specification's `VirtualMachine` is a guest physical address space, not a single memory extent. Tarwin therefore separates two ownership facts that are easy to conflate: `GuestExtent` is the lifecycle of one pinned backing object and `GuestAddressSpace` is the sparse per-page index that places many such extents in one machine. The separation matters because backing ownership is indivisible while guest-address lookup must be precise to one page.
        """#)

        DocText("Fixed-memory sparse index").docHeading(1).tocID("sparse-index")

        DocText(#"""
        `GuestAddressSpace` stores page leaves in a five-level radix tree, 512 nine-bit slots per node, over the guest page number. Five levels cover the architecture-independent 52-bit guest-address ceiling without a variable-depth loop. The machine supplies pinned word storage for nodes and pinned `GuestExtent` storage for backing lifecycles; neither structure allocates hidden kernel heap memory. Free radix nodes form an intrusive fixed-capacity list, and empty extent slots use their otherwise unused pin word as the free-list link. Lookup is exactly the fixed radix depth rather than a scan whose cost grows with the number of mappings, and slot allocation is constant-time rather than proportional to machine-owned capacity.
        """#)

        DocText(#"""
        A leaf encodes an extent slot, never a userspace capability. The extent remains the authority for pin token, permissions, write-trap state, detachment phase and shootdown ticket. Radix corruption is reported separately from absence. Once corruption is observed the address space refuses further mutation rather than guessing whether a page still names the backing a caller intends to reuse.
        """#)

        DocText("Publication and rollback").docHeading(1).tocID("publication")

        DocText(#"""
        Mapping runs entirely on the serialized virtual-machine address-space lane. The implementation first validates architectural range, memory-object offset, page alignment, permission rights and confidential-memory placement. It then reserves one extent slot and inserts every page leaf as private lane metadata. Only after the complete range is representable does it run the existing backing contract: pin once, install once, unpin exactly if installation refuses. A backing refusal therefore cannot leave half a mapping visible. The inserted leaves and any radix nodes allocated for the failed page path are rolled back before the call answers, and the extent slot returns to the fixed free list.
        """#)

        DocText(#"""
        Overlap is clean refusal, never replacement. Because occupancy is per page, adjacent extents are valid while any shared page is not. Metadata capacity is an exact `.capacity` outcome distinct from overlap, malformed input and backing refusal. This exactness lets the object layer enforce caller-visible errors without treating a full pinned-metadata arena as a memory-object permission failure.
        """#)

        DocText("Exact retirement").docHeading(1).tocID("retirement")

        DocText(#"""
        Unmapping names exactly one whole extent. A partial range is `notFound`, even when every byte is inside a larger mapping, because the backing pin cannot be partially released and splitting it would fabricate two ownership tokens from one. A range spanning several extents is likewise absent rather than destructive. This is a deliberate ownership rule, not a missing convenience: if partial unmap is ever added, memory backing first needs an exact subdividable-pin contract.
        """#)

        DocText(#"""
        Before retirement may begin, the address space proves every page in the range still names the exact extent, so backing is never released and only then discovered to have an unremovable radix alias. Synchronous retirement detaches the stage-two interval, completes invalidation and only then unpins backing. Asynchronous retirement composes the ticketed tarwin-mm shootdown lifecycle: busy or pending states keep both radix metadata and backing quarantine, mismatched completion evidence fails closed, and only completion of the extent's own ticket unpinning backing permits leaf removal. The slot and nodes become reusable only after that complete evidence, never merely after detachment or IPI delivery.
        """#)

        DocText("Confidential shared-memory boundary").docHeading(1).tocID("confidential-boundary")

        DocText(#"""
        A confidential virtual machine has an architectural private/shared split fixed at half its admitted address width. Ordinary host-controlled stage-two mappings are valid only wholly in the shared half. A range in private memory or one straddling the boundary is invalid, because private frames enter the machine through confidential donation, measurement and platform population rather than ordinary backing installation. This keeps the address-space index from becoming a confused-deputy path around confidential frame ownership.
        """#)

        DocText("Page-granular write tracking").docHeading(1).tocID("write-tracking")

        DocText(#"""
        Software dirty tracking must not lose first-write evidence merely because one backing object covers many pages. The radix leaf therefore carries one page-local write-trap metadata bit alongside its extent slot. Arming or clearing a trap uses a fixed-depth lookup and calls the architecture composition with the extent base, exact page base, backing pin and requested permission; the difference between page and extent base is what lets that composition update the correct backing subrange even when the pin token is opaque to the portable index. Trapping removes only write authority, preserving execute authority on read/write/execute memory. Metadata changes only after the architecture reports the requested translation state. A dirty bitmap or ring mark is published before the write is released, and a full lossless ring is backpressure rather than permission to drop the write trap.
        """#)

        DocText(#"""
        This page-local state deliberately coexists with the older whole-extent `GuestExtent.trapWrites` transition rather than overloading it. Whole-extent trapping remains correct for the established one-page composition, while multi-page extents use `trapWritesForPage` and `retryWriteForPage`. `DirtyPages` and `DirtyRing` provide fault-path adapters that publish bitmap or ring evidence through those operations, including lossless ring backpressure. On aarch64, `ArmStageTwo.changePinnedPagePermissions` is the exact architecture transition; `GuestRadixTables.changePinnedPagePermissions` provides the same contract for Sv48x4, NPT and EPT. Each proves the old leaf belongs to the same contiguous backing, detaches only the selected page, invalidates around installation and treats incomplete rollback or invalidation evidence as backing quarantine. Retiring occupancy clears the leaf and its metadata together, so a later mapping at the same address cannot inherit a stale trap.
        """#)

        DocText("Typed call composition").docHeading(1).tocID("typed-calls")

        DocText(#"""
        `changeAddressSpaceMapping` is the typed train-call composition boundary. It dispatches map and unmap numbers into the address space while preserving detailed outcomes for kernel object policy. The machine's guest-address width and page size are immutable creation facts held by the address space, so individual calls cannot reprogram them. Architecture compositions still supply the real pin, stage-two install, detach and invalidation operations; the radix object supplies exact selection, rollback, lifetime ordering and scale-independent lookup.
        """#)
    }
}
