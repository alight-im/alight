import DocKit

/// DocKit conversion of `GP-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-064 — Section 13.9 has the kernel randomize the base of each GPU address space with at least…", path: "tarwin/decisions/gp/gp-064-section-13-9-has-the-kernel-randomize-the-84249d3d")
enum DecisionGP064Section139HasTheKernel84249D3D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 13.9 has the kernel randomize the base of each GPU address space with at least 24 bits of entropy, Appendix A.2 keeps a part of every user address space for them, and section 22.1 rule 3 makes a process GPU address space the driver's; no call lets a driver ask the kernel where one goes, and `GpuAddressReservations` was called by nothing in a kernel. The private call index gains bank `0x10700` with `DeviceSlot.releaseAddresses` 67328 and `DeviceSlot.reserveAddresses` 67329 (a new bank, because a name added to `0x10500` would renumber it; `0x10600` is the Launcher's). `reserveAddresses(slot, client, bytes)` answers the base of a range of the client's GPU region that the kernel drew with one word of its own generator (`AddressReservationCallMachine.addressReservationWord`, fetched before any lock; `Busy` when none is ready, never a caller's value) and that shares no address with another GPU address space of that process, whichever device's driver made it; `releaseAddresses(slot, client, base)` gives it back. The slot is named with `MANAGE` and must be the calling process's; the client is named by a `Process` handle of which no right is asked (TW-037, as `describeMemory`). `KernelAddressReservationSpace` (`tarwin-gpu/gpu-kernel`) keeps, over storage the composition pins, one `GpuAddressReservations` table per process that holds reservations, found by hash of its header's address and holding a reference to the process until its last reservation is given back, and one grant per reservation, found by table and base, by IOMMU group and by table. A reservation is recorded under the device lock with the lease's group and epoch, so it is ended only through the device that made it, a group's teardown (`revoke(group:)`, called with `revokeMaps`, section 19.6 step 1) gives back every reservation its driver made, and a process's exit (`withdraw(client:)`) gives back its own and frees its table. A reservation costs the logarithm of the client's own count, bounded by the per-process capacity the composition chooses, however many processes hold address spaces (`AddressReservationSpaceBenchmarkTests`: 16 against 4,000 processes). The granule and the page size are the composition's, checked by `GpuAddressReservations.accepts`; a size that is not a nonzero multiple of the granule or leaves fewer than 2^24 positions is `InvalidArgument`, a full table or pool `OutOfMemory`. The reservation only places the range: the translations in it remain the driver's through `Iommu.map` and the shared-virtual path. Gap: no kernel image implements `AddressReservationCallMachine` or registers `AddressReservationCalls` yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2693, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
