import DocKit

/// DocKit conversion of `GP-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-066 — Ember.md section 9 says \"buffers are linear byte ranges\", section 5 that a command…", path: "tarwin/decisions/gp/gp-066-ember-md-section-9-says-buffers-are-linear-110238e2")
enum DecisionGP066EmberMdSection9SaysBuffers110238E2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ember.md section 9 says "buffers are linear byte ranges", section 5 that a command references memory "through a GPU virtual address or local object binding established for that context", section 8 that the driver validates every virtual address against the context's live bindings, and section 3 that closing the last client reference does not release device memory until GPU work, CPU mappings and DMA mappings have drained; none says how a buffer, its GPU address and those drains are tied together, and the driver contract had no buffers. `KMetalBufferTable` (`tarwin-gpu/kmetal-driver/Sources/TarwinKMetal/Buffer.swift`) is the buffers of one driver-managed address space. `create` takes the buffer's GPU address from the space's `KMetalAddressAllocator` and names the buffer as the range's owner there (`allocate(bytes:owner:)`, answered by `holder(of:bytes:)`), so an address leads to its buffer by the allocator's one descent and no second index can disagree with it. Access is the device's (`deviceRead`, `deviceWrite`, `deviceExecute`; Ember.md section 7 rule 5) and a buffer that would be both writable and executable is not made. A command's range is validated either as buffer, offset and length or as GPU address and length; both answer only for a nonempty range wholly inside one open buffer of the asking context and epoch whose access covers the use, bounded by the bytes the buffer was created with and not by the granule the allocation was rounded to. `close` ends the reference on its first call, so the buffer names nothing in new work from then on, and answers `draining` until no submitted work names the buffer (`beginUse`/`endUse`, counted by the family backend around publication and completion), the caller's evidence says CPU and DMA mappings drained, and the allocator's `free` was told the device and IOMMU hold no translation; only then do the addresses return to the space (`released`). It takes no context, so the buffers of an ended epoch are released by the same order. A buffer is closed only through the space it stands in (`refused` otherwise, and it stays open). All buffers of one space belong to one table, since the owner word is the table's reference. Every operation is a direct index plus a generation and, for the address form, the allocator's logarithmic lookup (measured: close, create and validate together cost no more with 262,144 live buffers than with 4,096). On Tarwin `KMetalTarwinAddressSpace.withAllocator` hands the table the allocator over the kernel's reserved range, and the range cannot go back to the kernel while a closed buffer still drains. Gap: no command encoder or family backend names buffers yet, so `beginUse` has no caller outside the tests.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        22.1; Ember.md 3, 5, 7, 8, 9
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2695, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
