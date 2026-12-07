import DocKit

/// DocKit conversion of `AH-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-035 — Peer-to-peer DMA on the hosted IOMMU (PeerApertures.swift).", path: "tarwin/decisions/ah/ah-035-peer-to-peer-dma-on-the-hosted-iommu-ce8bbb8a")
enum DecisionAH035PeerToPeerDmaOnTheCE8BBB8A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Peer-to-peer DMA on the hosted IOMMU (`PeerApertures.swift`). A `HostedAperture` is a device's memory aperture: whole pages of device memory at a bus address inside the unit's address width, backed by host pages the device model owns (`addAperture`), until the device stops decoding it (`removeAperture`, which waits out transfers in flight). `mapAperture` maps pages of one into a domain as `map` maps host memory, with the same direction bits, caches and invalidation; a transfer through a mapping or cached translation whose aperture is gone is refused and recorded (`peerAbsent`), and an aperture added again at the same bus address is another aperture. The bus is modelled as far as it decides isolation: `connect(devices:redirects:)` puts 2 to 32 devices, each below at most one switch, below a switch that either redirects their requests upstream to the unit or routes them itself. Below a switch that does not redirect, a request whose address lies in a peer's aperture (by bus address; at most 256 apertures below one switch, disjoint) goes to the peer before the unit sees it, whatever the requester's domain maps there and whether or not it is attached to one, with no fault and no direction check; `directPeerTransferCount` counts them. `reachesDirectly(_:_:)` is the platform fact the kernel reads. Requests with a PASID (AH-034) are not routed by a switch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.4 item 4 allows peer-to-peer DMA only when the platform's ACS and IOMMU configuration keep the transfer isolated, and section 19.2 gives a slot one IOMMU group when the hardware cannot isolate its members; both are decisions the kernel makes from facts about the bus, so a host test needs a bus on which a wrong decision shows. PCIe routes a memory request by address at the first switch that claims it unless ACS redirect sends it upstream, which is what the model keeps and all it keeps of the hierarchy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2043, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
