import DocKit

/// DocKit conversion of `DV-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-133 — Virtio-net receive TCP segmentation is negotiated as GUEST_TSO4, GUEST_TSO6 and…", path: "tarwin/decisions/dv/dv-133-virtio-net-receive-tcp-segmentation-is-negotiated-as-8e6db36c")
enum DecisionDV133VirtioNetReceiveTcpSegmentationIs8E6DB36C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net receive TCP segmentation is negotiated as GUEST_TSO4, GUEST_TSO6 and GUEST_ECN only behind GUEST_CSUM. The driver remains a single-buffer receiver: mergeable receive buffers, UFO/USO and RSC_EXT are not claimed, so `num_buffers` must be one, UDP GSO types are invalid, and RSC_INFO is a protocol error rather than metadata to ignore. A valid TCPv4/TCPv6 GSO completion must carry NEEDS_CSUM and a nonzero MSS; it is reported to the network ring as checksum validation, TCP segmentation and receive coalescing with that MSS. Virtio's `hdr_len` is explicitly untrusted and is not used to parse the train; the network stack validates the frame bytes and restates length fields under its own contract. When either guest TSO feature is negotiated, receive postings are the virtio large-receive maximum of 65,550 frame bytes rather than the MTU-sized posting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires receive-side segmentation/coalescing offload where the interface provides it, and tarwin-net already defines the wire meaning of a coalesced TCP train. The virtio specification makes GUEST_CSUM the dependency of guest TSO, makes NEEDS_CSUM and `gso_size` mandatory with GSO, warns drivers not to rely on `hdr_len`, and restricts the single-buffer form to exactly one buffer. Translating only negotiated TCPv4/TCPv6 evidence preserves those contracts without copying or trusting device metadata beyond its precise meaning; malformed reports break the driver queue closed instead of delivering an ambiguous train. `NetTests` covers exact completion acceptance and each capability/protocol refusal; `NetServiceTests` covers the ring-facing translation; `NetRestartTests` proves the restart-safe completion path reads the whole modern header; `MmioTests` covers feature dependencies.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2855, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
