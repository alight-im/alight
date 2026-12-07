import DocKit

/// DocKit conversion of `DV-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-013 — DmaBuffer.create requires the Memory range's offset and length to be multiples of the…", path: "tarwin/decisions/dv/dv-013-dmabuffer-create-requires-the-memory-range-s-offset-a4334c4e")
enum DecisionDV013DmabufferCreateRequiresTheMemoryRangeA4334C4E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DmaBuffer.create` requires the Memory range's offset and length to be multiples of the domain's IOMMU page size. Unaligned ranges are invalid rather than rounded: rounding would either expose bytes outside the caller's range to the device or detach the device's view from the Memory object's bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.4 names a Memory range without an alignment contract, while IOMMU translation is page-granular and partial-page exposure is not the requested range. DeviceKit's `DmaPool` already allocates DMA-visible memory with alignment constraints, so fail-closed page alignment is the narrowest safe kernel rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1121, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
