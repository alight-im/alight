import DocKit

/// DocKit conversion of `GP-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-085 — KMetal GPU memory composition validates the memory manager's exact object, not a…", path: "tarwin/decisions/gp/gp-085-kmetal-gpu-memory-composition-validates-the-memory-manager-e17c6f7d")
enum DecisionGP085KmetalGpuMemoryCompositionValidatesTheE17C6F7D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        KMetal GPU memory composition validates the memory manager's exact object, not a driver-restated one: system-memory publication resolves the Memory kernel object to its memory-manager handle, reads byte count and RAM/device-memory character from that object, requires the DMA span in memory-manager page units, treats executable fetch as device-read DMA, and carries device plus slot epoch in a non-owning proof. Device-local memory is registered and represented as exact `.physical`/`.mmioRange` Memory objects over the trusted aperture; cache attributes are not frozen into the object proof because CPU-visible BAR mappings choose the required never-executable device-memory attributes at mapping time. The bridge does not require DeviceShareable for GPU DMA validation because section 19.4 makes capability rights and pinning the DMA boundary while DeviceShareable is LibTessera's device-stream export property.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 22.7 rule 6 lists the exact Memory object, DMA buffer, IOMMU domain, direction, byte count, charge, context, device and slot epoch as one composition, but does not say which layer supplies each fact. Reading object shape from TarwinMM closes the mismatch of validating one object's koid with another object's size; requiring memory-manager page units matches the only pinning implementation rather than inventing subpage DMA. Section 22.7 rule 3 explicitly makes executable fetches require device-read DMA access even when the translation is not an ordinary data read. Tests cover exact/wrong objects, direction, overlapping publication, CPU-visible device-memory aliases, retirement blocking and scale-independent validation beside 4,096 unrelated Memory objects.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3034, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
