import DocKit

/// DocKit conversion of `DV-134` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-134 — Virtio-net UDP segmentation transmit uses HOST_USO alone for both IPv4 and IPv6 and…", path: "tarwin/decisions/dv/dv-134-virtio-net-udp-segmentation-transmit-uses-host-uso-661ec796")
enum DecisionDV134VirtioNetUdpSegmentationTransmitUses661EC796 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net UDP segmentation transmit uses HOST_USO alone for both IPv4 and IPv6 and emits VIRTIO_NET_HDR_GSO_UDP_L4. It is accepted only after the same whole-frame and pseudo-header-seed evidence as TCP segmentation proves one UDP superframe, a nonzero MSS smaller than the UDP payload, and exactly one TCP-or-UDP segmentation request. `hdr_len` is exact through the UDP header. UFO is not inferred, and receive USO is outside this transmit translation rather than approximated from host evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires UDP segmentation offload when hardware has it, while virtio distinguishes USO (separate UDP headers) from legacy UFO fragmentation and gives HOST_USO no IP-family split. The Tarwin wire already carries one large UDP payload with its segment size, so the exact transport layout is sufficient to choose UDP_L4 for either family; inferring UFO would change wire semantics and is not permitted. Rejecting simultaneous TCP and UDP bits avoids attributing one frame to two incompatible replication contracts. `NetServiceTests` covers IPv4 and IPv6 metadata, capability refusal, protocol/bit mismatches and the MSS boundary; `MmioTests` covers the high feature bit and its CSUM dependency; the maximum-frame UDP segmentation benchmark proves fixed-header validation at scale.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2856, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
