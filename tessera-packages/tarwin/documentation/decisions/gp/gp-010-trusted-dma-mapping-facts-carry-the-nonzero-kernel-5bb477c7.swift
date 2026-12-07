import DocKit

/// DocKit conversion of `GP-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-010 — Trusted DMA mapping facts carry the nonzero kernel device identity of the IOMMU…", path: "tarwin/decisions/gp/gp-010-trusted-dma-mapping-facts-carry-the-nonzero-kernel-5bb477c7")
enum DecisionGP010TrustedDmaMappingFactsCarryThe5BB477C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Trusted DMA mapping facts carry the nonzero kernel device identity of the IOMMU domain's slot in addition to the object identities. A GPU address space or user-mode queue publishes a system-memory translation only when that trusted device equals the space or queue's device; device-local validation already performs the same table-identity check.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        GP-005 and GP-006 proved the Memory/DmaBuffer/IOMMU composition but did not bind it to the device named by the translation or queue. Without that identity, a correctly formed DMA mapping for one device could be represented as backing for another device with a different aperture, firmware contract or reset epoch. The device registry owns the domain-to-slot relationship, so carrying it in trusted facts closes the substitution without trusting driver input or scanning unrelated slots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1283, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
