import DocKit

/// DocKit conversion of `AH-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-064 — Section 19.3 has MmioRange.map map registers into the driver and section 22.3 has a…", path: "tarwin/decisions/ah/ah-064-section-19-3-has-mmiorange-map-map-registers-081d0837")
enum DecisionAH064Section193HasMmiorangeMap081D0837 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 19.3 has `MmioRange.map` map registers into the driver and section 22.3 has a doorbell page mapped write-only into a client, and neither says what a hosted machine gives a process for either; until now a device model was reachable from kernel address space only (`mapDeviceMemory`). `HostedAddressSpace.mapDevice` (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/UserDeviceMemory.swift`) maps whole pages of a `HostedDeviceRegisters` model at a page-aligned device offset with `.read`, `.write` or both and the attributes of AH-026; `HostedMachine.userDeviceLoad` and `userDeviceStore` are a user instruction's one access of 1, 2, 4 or 8 naturally aligned bytes, and anything else is `HostedExecutionFault.access`, the process's page fault. A device page is kept apart from memory pages: an address holds one or the other, `.execute`, `.tagged` and `.shadowStack` are refused when it is mapped (a device model has no instruction bytes, tags or return addresses), `protect` refuses it (the access is the mapping's; a kernel changes it by mapping again), and the kernel's user copies and direct accesses find it unmapped, because a bulk copy has no access width a device model could be given and section 10.3 gives the kernel no reason to copy from registers. Device pages are looked up in the address space on every access rather than cached per CPU, so `unmap` needs no inter-processor interrupt for them and nothing made after it returns reaches the device; an access already inside the model may be finishing, as for a kernel mapping. Removing part of a write-combining mapping delivers what the whole mapping held, and the last page's removal (or the space going away) closes it. Section 22.3 makes a grant depend on whether the client's translation can refuse loads: `offersWriteOnlyUserMappings` is that hardware fact, true by default because the hosted machine is itself a device model beneath the kernel that receives every access, and settable to false only while no device page is mapped; there a `.write` mapping is one the hardware lets loads through, counted in `writeOnlyDeviceLoadCount`, in the manner of AH-038's controls.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2072, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
