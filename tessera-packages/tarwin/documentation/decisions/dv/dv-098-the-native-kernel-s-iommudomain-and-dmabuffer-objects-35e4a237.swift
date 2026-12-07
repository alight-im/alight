import DocKit

/// DocKit conversion of `DV-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-098 — The native kernel's IommuDomain and DmaBuffer objects belong to KernelDeviceSpace, and…", path: "tarwin/decisions/dv/dv-098-the-native-kernel-s-iommudomain-and-dmabuffer-objects-35e4a237")
enum DecisionDV098TheNativeKernelSIommudomainAnd35E4A237 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's `IommuDomain` and `DmaBuffer` objects belong to `KernelDeviceSpace`, and `KernelDeviceContext` conforms to `SlotDomainCallContext` and `DmaCreateContext`. (1) A slot object carries one `IommuDomain` object and one `SlotDomain` with a fixed run of mapping entries (`mappingsPerSlot`, from the storage the composition gives the new initializer); the domain exists when the composition's `DeviceDmaHardware.geometry` gives the group a valid aperture and page size at assignment. A slot without a domain (no geometry, or a space built without DMA storage) answers `DeviceSlot.iommuDomain` with `DeviceLost`. (2) `DmaBuffer` objects come from one pool for the machine, taken and returned in constant time; an empty pool is `OutOfMemory` after one settle and reclaim, a full domain is the domain-capacity status of `dma_buffer_create`. (3) Both calls run under the caller's handle-table lock and then the device lock, so pinning and mapping are serialized with revocation: a mapping is either retired by it or refused. (4) Closing the last handle to a buffer only queues it; `settle` retires the mapping through `SlotDomain.retireBuffer` in the order detach, translation-unit invalidation, device translation-cache invalidation, write drain, unpin. A step that cannot finish leaves the buffer queued with its pin and its I/O address reserved, and the next `settle` resumes at that step. (5) Group revocation wraps the composition's `GroupTeardown`: its `retireDma` (stop the group's requesters and drain) is followed by `SlotDomain.revokeAll`, which retires every mapping in the same order before `reset` runs; the domain is sealed first, so no mapping is added once revocation began. When the registry no longer holds the lease (the device left the machine) the mappings are retired the same way without the composition's steps. (6) Slot storage is not reused until its ranges, its domain object and every buffer made from it have been destroyed; buffers handed out before revocation stay closable and answer nothing. (7) `settle` attempts queued buffers first and slots second, each within its share of the limit, so a buffer whose hardware does not answer cannot starve slot teardown. (8) The existing initializer, `settle(limit:cpu:teardown:)`, `createSlot(…isolate:)` and `DeviceCallMachine` conformers without `dma()` keep working and give a space with no domains.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.4 fixes the rules (a device reaches only what its domain maps, mappings pinned for their lifetime, unmap before unpin, revocation before reset) and is silent on which kernel object owns the storage and when the steps run. Keeping the domain in the slot object makes its lifetime the lease's, which is what rule 5 of 19.2 revokes. Retiring in `settle` keeps `destroy` constant work under any lock, as DV-096 does for slots. `DeviceLost` for a slot without a domain widens nothing and needs no new status. Limits: a domain's mappings are scanned linearly, bounded by `mappingsPerSlot`; pin and map run under the global device lock; a mapping quarantined at creation stays in its domain until revocation (DV-095). Tests `kernel/Tests/TarwinDeviceKernelTests/DmaTests.swift`; benchmark `testAMappingCostsTheSameHoweverManyDevicesHoldMappings` (create and close with 16 and 2,000 devices holding mappings). No linked kernel supplies a `DeviceDmaHardware` yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2408, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
