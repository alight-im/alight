import DocKit

/// DocKit conversion of `DV-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-135 — Virtio-net receive UDP segmentation is negotiated as GUEST_USO4 and GUEST_USO6 only behind GUEST_CSUM.", path: "tarwin/decisions/dv/dv-135-virtio-net-receive-udp-segmentation-is-negotiated-as-98d5e8e6")
enum DecisionDV135VirtioNetReceiveUdpSegmentationIs98D5E8E6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net receive UDP segmentation is negotiated as GUEST_USO4 and GUEST_USO6 only behind GUEST_CSUM. Either large-receive feature makes the single-buffer posting the virtio 65,550-frame-byte maximum. Because UDP_L4 is one GSO type for both IP families, accepting it requires frame-byte evidence at completion: the exact Ethernet/IP layout must reach a UDP header in the negotiated family without IPv4 options or IPv6 extension headers (the fixed shape Tarwin can re-head), NEEDS_CSUM and a nonzero `gso_size` must be present, the TCP-only ECN bit must be clear, and `num_buffers` must remain one. The completion is reported as Tarwin UDP segmentation with that payload segment size, not as TCP receive coalescing; checksum bits retain their independent meaning. `hdr_len` remains untrusted, while UFO and mergeable receive buffers remain unclaimed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires UDP segmentation offload where the interface provides it, and virtio 1.3 splits guest USO by IP family without splitting its GSO type. Metadata alone therefore cannot prove whether a completion is authorized; parsing only the fixed transport headers is the smallest fail-closed evidence and does not duplicate the network stack's later train validation or re-heading. Requiring exact family evidence prevents a device that offered only USOv4 from injecting USOv6 authority. `NetTests` covers both families, missing evidence, wrong family/protocol, option/extension shapes, ECN, checksum and MSS refusals plus fixed-header maximum-frame cost; `MmioTests` covers high-bit negotiation dependencies; `NetRestartTests` proves the completion path supplies frame bytes without replaying receive postings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2857, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
