import DocKit

/// DocKit conversion of `DV-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-121 — Legacy-mode VT-d joins the kernel DMA adapter boundary as VtdLegacyTranslation…", path: "tarwin/decisions/dv/dv-121-legacy-mode-vt-d-joins-the-kernel-dma-fa769437")
enum DecisionDV121LegacyModeVtDJoinsTheFA769437 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Legacy-mode VT-d joins the kernel DMA adapter boundary as `VtdLegacyTranslation` (`tarwin-device/Sources/TarwinDevice/DmaTranslation.swift`). Its aperture is every nonzero 4 KiB IOVA below 2^39, its domain limit is the unit's reported domain-address width, and it never claims device translation caches. Construction takes the physical address width because the unit registers report the guest IOVA width, while `VtdDomain` must also reject table and memory frames above the machine's physical reach. `bind` accepts only a requester representable in the legacy root/context encoding and refuses a requested device cache; activation synchronously invalidates both the context cache and IOTLB after the context entry is published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.4 requires synchronous invalidation before an IOVA or requester can be reused but does not name the legacy unit's publication step. Legacy VT-d caches negative context entries, so publishing a binding without invalidating both caches could leave the requester blocked or translation stale; the pair is global because the legacy register interface has no narrower context invalidation in the implemented profile. Refusing ATS rather than emulating it preserves exact directions and prevents the kernel from believing a device cache invalidation happened when the profile cannot issue one. The independent root-context-table walker test drives the generic `DmaTranslation` oracle over an enabled unit, including cross-domain isolation, exact directions, quarantined reuse and retirement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2713, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
