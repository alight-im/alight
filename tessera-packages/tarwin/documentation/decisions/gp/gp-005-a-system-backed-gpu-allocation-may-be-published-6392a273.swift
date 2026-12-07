import DocKit

/// DocKit conversion of `GP-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-005 — A system-backed GPU allocation may be published to a device only after it is charged…", path: "tarwin/decisions/gp/gp-005-a-system-backed-gpu-allocation-may-be-published-6392a273")
enum DecisionGP005ASystemBackedGpuAllocationMay6392A273 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A system-backed GPU allocation may be published to a device only after it is charged and the exact trusted composition is validated: the Memory object identity, DmaBuffer identity, IOMMU-domain identity, mapping identifier, direction, byte count and Memory-object range all match. The validated span bytes equal the charged allocation bytes, although the Memory object may be larger and the span may start at an offset. The resulting binding proof carries no ownership; the caller already holds the object references whose destruction performs unpin and invalidation and discards the proof with either object or the slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.1 requires system memory for GPUs to be Memory objects mapped through DmaBuffers, but does not define how the GPU allocator proves that relationship before publication. Checking object kinds and kernel object identities at the composition boundary prevents a driver from substituting client-supplied IDs or another object, while requiring the charged byte count prevents publishing a smaller DMA span as the whole allocation. Keeping the proof non-owning avoids a second lifetime authority beside the Memory and DmaBuffer objects.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1278, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
