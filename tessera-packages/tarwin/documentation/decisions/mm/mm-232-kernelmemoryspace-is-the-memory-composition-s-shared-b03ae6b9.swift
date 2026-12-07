import DocKit

/// DocKit conversion of `MM-232` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-232 — KernelMemorySpace is the memory composition's shared-virtual-addressing owner (section 13.12).", path: "tarwin/decisions/mm/mm-232-kernelmemoryspace-is-the-memory-composition-s-shared-b03ae6b9")
enum DecisionMM232KernelmemoryspaceIsTheMemoryCompositionSB03AE6B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelMemorySpace` is the memory composition's shared-virtual-addressing owner (section 13.12). The binding's `process` identity is the address-space name itself — the boot-local, generation-checked value `adoptAddressSpace` answers — so a stale binding never resolves to a later tenant of the same slot. The kernel pins one `SharedVirtualBinding` per (device, PASID) pair that may be bound at once and passes it with a `SharedVirtualAddressingIndex` to the initializer; an empty buffer is a kernel without such devices. `bindDeviceMemory`/`unbindDeviceMemory` are the device layer's bind and retirement entries (`unbind`'s closure is section 22.1 rule 7's detach, invalidate and drain), `serviceDeviceFault` resolves a PRI/ATS request under the memory lock exactly as a CPU fault — decompression, swap-in and copy-on-write included, with the same pre-resolution revocation of every translation of the old frame a device write on a shared copy-on-write page requires — and answers only the permission the device context may publish. Memory revocation propagates: `revokeTranslations` and the range form `revokeRangeTranslations` take an `invalidateDevice` closure and, for every address space they revoke in, enumerate the process's bindings through the process-wide index (MM-231) and invalidate `[base, base + size)` on each, so compression, swap, copy-on-write, decommit, protect and unmap never leave a device an access the processor no longer has; a refusal fails the revocation exactly as a table refusal does, though the processors' translations already revoked stay revoked and cost their owners a fault. The machine hook is `MemoryCallMachine.invalidateDeviceTranslations`, never sleeping, complete at return; at address-space teardown every binding still naming the process is dropped with one whole-range invalidation each, because the frames are being freed either way and section 22.1 rule 7's orderly retirement did not reach them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.12 requires device page requests serviced "like CPU faults, with the same permissions" but does not say where bindings live or how revocation reaches a device translation cache. Without propagation a compressed or unmapped frame could still be written through a stale device translation while it serves another owner, so propagation is part of the same-permissions contract, not hardening. The address-space name is the one stable process-memory identity the composition already holds (MM-229 uses it for freeze), so no second identifier is invented; generation validation makes a dead process's binding unserviceable even before retirement reaches it. Wholesale invalidation at teardown is the memory-side close of the hole the ordering of section 22.1 rule 7 owns on the device side: a driver that died before unbinding cannot otherwise be relied on, and the invalidation is the IOMMU's, not the driver's. Tests `SharedVirtualTests` in `tarwin-mm/memory-kernel` (propagation, refusal, fault servicing, teardown, unbind, validation) and `dropAllRemovesEveryBindingOfAProcessInOneWalk` in tarwin-mm.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2850, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
