import DocKit

/// DocKit conversion of `DV-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-005 — Peer-to-peer DMA consent is an exact, manager-authenticated pair of live group leases…", path: "tarwin/decisions/dv/dv-005-peer-to-peer-dma-consent-is-an-exact-1ae02261")
enum DecisionDV005PeerToPeerDmaConsentIs1AE02261 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Peer-to-peer DMA consent is an exact, manager-authenticated pair of live group leases plus source aperture and access. Source and target groups must be distinct; a same-group transfer is never accepted as isolated. Peer mappings share the target domain's random IOVA allocator and retirement sequence, with the consent identifier occupying the reservation field normally used for a memory pin. Source-slot teardown must sweep target domains for the exact source group and epoch before the aperture may be reset or reassigned; target-slot teardown uses ordinary domain revocation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.4 permits peer DMA only when both drivers agree and ACS/IOMMU isolation is preserved, but does not define the consent representation or teardown ordering. Treating same-group members as inseparable follows §19.2's group rule. Reusing the domain allocator and invalidation sequence keeps peer IOVAs from becoming a second allocation authority, while exact-epoch sweeps avoid either stale aperture access or needless destruction of mappings belonging to a replacement epoch.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1071, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
