import DocKit

/// DocKit conversion of `NET-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-019 — TCP segmentation offload is a transport publication batch, not a loss-state batch.", path: "tarwin/decisions/net/net-019-tcp-segmentation-offload-is-a-transport-publication-batch-cdcee6ce")
enum DecisionNET019TcpSegmentationOffloadIsATransportCDCEE6CE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP segmentation offload is a transport publication batch, not a loss-state batch. A plain-TCP connection may concatenate contiguous first-transmission payload into one IP packet up to the smaller of the IPv4/IPv6 65,535-byte packet limit and the attached copy bridge slot, reserving a maximum-sized TCP header when computing payload capacity; it still installs one MSS-sized Flight per hardware segment, so cumulative ACKs, SACK, RACK, retransmission and congestion accounting behave exactly as they would without TSO. Egress carries the exact segment payload size separately from frame bytes, written synchronously at publication rather than inferred later from mutable PMTU or connection state, the wire packet uses a checksum seed because segmentation hardware necessarily owns per-segment checksum completion, pacing and fair-queue cost charge the expanded per-segment headers rather than merely the stored superframe bytes, and retransmissions remain ordinary segment-sized packets. TSO is disabled while MP_CAPABLE is proposed or capable, on MP_JOIN subflows and infinite-fallback mappings, and in AccECN mode because hardware cannot rewrite DSS mappings or per-segment feedback options; a connection that fell back to plain TCP is eligible. When VPN capture selects a superframe, the worker expands it into independent checksummed wire packets and accepts that expansion into the tunnel queue atomically; tunnel user space never receives a link-layer pre-segmentation representation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.4 requires consumption of hardware TCP segmentation but does not define its interaction with TCP loss state, MPTCP, AccECN, backpressure or tunnel endpoints. Keeping Flight granularity outside the device contract preserves RFC 9293 behavior without depending on how many segments the device actually emits. Exact metadata and capacity stamping are required because peer MSS, PMTU and copy-pool geometry are not recoverable from link MTU alone. Software expansion only at tunnel capture preserves honest inner IP packets while leaving physical transmission fully hardware-offloaded.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1423, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
