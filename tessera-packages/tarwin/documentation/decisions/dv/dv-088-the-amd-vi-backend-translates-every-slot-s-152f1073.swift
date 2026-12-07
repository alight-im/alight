import DocKit

/// DocKit conversion of `DV-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-088 — The AMD-Vi backend translates every slot's DMA with a three-level host (version 1) I/O…", path: "tarwin/decisions/dv/dv-088-the-amd-vi-backend-translates-every-slot-s-152f1073")
enum DecisionDV088TheAmdViBackendTranslatesEvery152F1073 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The AMD-Vi backend translates every slot's DMA with a three-level host (version 1) I/O page table: 39-bit input, 4 KiB leaves, its own nonzero domain ID, and leaf permissions exactly equal to the pin's direction, so a device-write mapping is not device-readable. A disabled unit and an invalid device-table entry both forward transactions untranslated, so cold start requires the caller's assertion that no device can issue DMA, refuses a unit firmware left enabled or with guest translation or page requests on, writes every device-table entry valid with no permission before enabling, and ends with INVALIDATE_IOMMU_ALL; a unit without that command is refused. Domain 0 is never assigned: it is what a blocked entry reports. Every command batch ends in a COMPLETION_WAIT that stores a value fresh for that batch in kernel memory, is polled to that value, and is never queued behind an unfinished batch; a stopped command buffer is emptied and restarted and its batch stays failed. Because the unit completes a device-cache invalidation whose device never answered (after the one-second invalidation timeout the kernel programs), such an invalidation succeeds only if no timeout event for that device is pending and no event was lost. The IVRS reader accepts the one unit of the segment whose entries cover the requester, resolves the alias the requester's transactions arrive under, and refuses unity-mapped (IVMD) blocks, pass-through device settings and unknown entries. Process address spaces by PASID are a separate domain kind (DV-089); interrupt remapping is not implemented for this unit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §5 requires AMD-Vi hardware with v2 page tables and §19.4 mandates per-slot domains, synchronous invalidation including device caches, and that a driver can reach only memory it mapped, but does not choose table format or the start protocol. Version 1 host tables are implemented by every AMD unit, including those with v2 tables, and are the only format with independent read and write permission bits (v2 tables are processor-format and cannot express a device-write-only page); v2 tables are what PASID process contexts (§19.4 item 5) need, and that part is the stated gap. AMD-Vi's architectural default is pass-through in three places (unit disabled, entry invalid, translation invalid), the opposite of §19.4's requirement, so blocking the whole table before enabling is the only fail-closed start. COMPLETION_WAIT is the architecture's only ordering point, and the command head pointer advances at fetch, not completion, so a stored value is needed; making it fresh per batch keeps a late wait from an abandoned batch from satisfying a later one. Treating a timed-out device invalidation as failure is required by §19.4(4): a page is not reused until the device's cache is known clean. Refusing IVMD blocks follows the same rule as `firmwareVtd`'s refusal of RMRR: honouring them would leave devices reaching memory no slot granted. PASID tables need the unit's guest-translation mode and are left for a separate change rather than half-implemented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2359, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
