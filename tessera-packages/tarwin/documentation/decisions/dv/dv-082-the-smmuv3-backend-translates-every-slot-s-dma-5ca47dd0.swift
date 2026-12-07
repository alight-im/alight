import DocKit

/// DocKit conversion of `DV-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-082 — The SMMUv3 backend translates every slot's DMA with stage 1, never stage 2: the domain…", path: "tarwin/decisions/dv/dv-082-the-smmuv3-backend-translates-every-slot-s-dma-5ca47dd0")
enum DecisionDV082TheSmmuv3BackendTranslatesEverySlot5CA47DD0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The SMMUv3 backend translates every slot's DMA with stage 1, never stage 2: the domain is context 0 of the group's context table with its own ASID in the NS-EL1 regime (VMID 0, private TLB maintenance), a 39-bit input range and 4 KiB leaves, and process address spaces for shared virtual addressing are further contexts selected by substream. Because AArch64 stage 1 cannot express write-only access, a device-write mapping is device-readable and is refused unless the caller holds read authority over the same memory. A unit without stage 1, AArch64 4 KiB tables or little-endian structures, with preset tables or queues, or whose stall model is forced, is refused; 52-bit output is used as 48-bit. Cold start refuses an enabled unit and a unit whose untranslated traffic is not aborted, and leaves that abort policy in place. Every command batch ends in a sync and is polled to consumption; a timeout or latched command error is an uncertain result that keeps the address, stream or substream quarantined, an illegal entry is replaced by a sync before the error is acknowledged, and no batch is queued behind an unfinished one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §5 mandates SMMUv3 and §19.4 mandates per-slot domains, synchronous invalidation including device ATCs, and PASID-bound process tables, but does not choose the translation stage or the fault model. Stage 2 would give exact write-only permissions, yet a stream entry has one stage 2 shared by all its substreams, so process tables bound by PASID would be translated a second time through the DMA domain; only stage 1 lets the DMA domain and process contexts coexist on one stream as §19.4(5) requires, and it leaves stage 2 free for nested assignment to guests (§23). Requiring read authority for device-write mappings keeps the permission widening explicit instead of silent. Forced stalling would hold faulting transactions inside the unit for a driver-controlled time, which contradicts terminate-and-restart (§19.6). Refusing takeover of an active or bypassing unit matches the cold-fence rule that isolation is established before any requester runs. Guests must not be given VMID 0.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1898, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
