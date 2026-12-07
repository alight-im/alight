import DocKit

/// DocKit conversion of `DV-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-011 — DeviceSlot.mmioRanges returns handles through a user UInt64 array with the count query…", path: "tarwin/decisions/dv/dv-011-deviceslot-mmioranges-returns-handles-through-a-user-0a1e7be1")
enum DecisionDV011DeviceslotMmiorangesReturnsHandlesThroughA0A1E7BE1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceSlot.mmioRanges` returns handles through a user `UInt64` array with the count query encoded as capacity zero, and reports the inventory total in `first` with the written handle count in `second`, so a short output is explicit rather than silently partial. `MmioRange.map` encodes cache as 0 for device-register attributes and 1 for write-combining framebuffer memory, takes offset and length relative to the enumerated aperture as page multiples, and returns the kernel-selected user address in `first`. Range handles carry only Manage and Map, are neither duplicable nor transferable, and are bound once at publication to an aperture index whose geometry is re-read from live enumeration on every use.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 names `mmioRanges` and §19.3 the mapping attributes but neither the wire encoding, the short-read semantics, nor how a range handle stays honest across BAR re-assignment and driver restart. Explicit totals prevent a truncated read being mistaken for the whole inventory; binding to an aperture index rather than a copied BAR means a stale or replacement handle cannot carry old geometry forward.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1077, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
