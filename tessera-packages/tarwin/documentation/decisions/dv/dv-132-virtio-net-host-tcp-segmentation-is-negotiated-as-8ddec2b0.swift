import DocKit

/// DocKit conversion of `DV-132` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-132 — Virtio-net host TCP segmentation is negotiated as HOST_TSO4, HOST_TSO6, HOST_ECN and…", path: "tarwin/decisions/dv/dv-132-virtio-net-host-tcp-segmentation-is-negotiated-as-8ddec2b0")
enum DecisionDV132VirtioNetHostTcpSegmentationIs8DDEC2B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net host TCP segmentation is negotiated as HOST_TSO4, HOST_TSO6, HOST_ECN and GUEST_HDRLEN, with feature masks extended to the virtio device-specific high bits 50...63 while bits 24...49 remain transport or future-extension space. The dependent bits are masked against the concrete offer: no TSO without CSUM and no ECN without a host TSO feature. A Tarwin TCP-segmentation request becomes TCPV4 or TCPV6 GSO only after the whole superframe's parsed layout and pseudo-header seed are exact, the TCP payload exceeds the MSS, and the matching IP-family feature was negotiated. `hdr_len` is the exact byte count through Ethernet, VLAN, network-extension and TCP headers; NEEDS_CSUM is always set for GSO; and virtio's ECN bit mirrors TCP CWR only when HOST_ECN is available. Oversized superframes are bounded by the network wire maximum rather than the interface MTU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires TCP segmentation offload when hardware has it, while the virtio specification leaves the driver to prove the packet shape behind the metadata it publishes. Exact layout evidence is already required for checksum offload and is the only non-copying evidence that hdr_len, csum placement and protocol family are truthful. Treating virtio GSO_ECN as TCP CWR follows the segmentation semantics implemented by the virtio interface: the replicated TCP header, not the IP ECN field, is what changes segmentation behavior. UDP segmentation needs separate UFO/USO evidence and is intentionally not inferred from this TCP path. `NetServiceTests` covers IPv4, IPv6, CWR, capability refusal, non-TCP refusal and MSS boundaries; `NetTests` checks the exact virtio header bytes; `MmioTests` proves feature dependencies are never written back to the device; the maximum-frame segmentation benchmark validates 512 superframes in fixed-header time without payload scanning.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2854, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
