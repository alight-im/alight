import DocKit

/// DocKit conversion of `DV-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-130 — Virtio-net transmit checksum placement understands 802.1Q/provider-tagged Ethernet…", path: "tarwin/decisions/dv/dv-130-virtio-net-transmit-checksum-placement-understands-802-1q-f997fa4e")
enum DecisionDV130VirtioNetTransmitChecksumPlacementUnderstandsF997FA4E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net transmit checksum placement understands 802.1Q/provider-tagged Ethernet frames and IPv6 extension chains whose headers have exact length rules: hop-by-hop, routing, destination options, mobility, HIP, Shim6 and AH. Fragmented packets, ESP, unknown extension types and truncated chains are refused for checksum offload rather than approximated. The virtio service parses logical frame bytes through the contiguous or scatter/gather layout in bounded cached chunks, with the scatter cursor moving forward through the vector list; it never materializes a packet merely to fill the virtio checksum header.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires network drivers to use the checksum offload the hardware has, while the virtio specification's `csum_start` is a byte position in the presented packet. The specification does not limit real traffic to untagged Ethernet or extension-free IPv6, so refusing those ordinary shapes would make the offload unavailable to exactly the traffic the network stack is required to carry. Fragmented and encrypted packets do not expose one whole-datagram transport checksum position to the driver, making fail-closed refusal the only honest behavior there. `NetTests` covers VLAN nesting, extension length arithmetic and malformed chains; `NetServiceTests` proves long chains across scatter boundaries, bounded chunked reads instead of a whole-frame copy, and maximum-frame streaming cost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2847, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
