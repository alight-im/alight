import DocKit

/// DocKit conversion of `NET-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-034 — Endpoint-filter probes compose with tarwin-net through the same kind of layer-4 seam as…", path: "tarwin/decisions/net/net-034-endpoint-filter-probes-compose-with-tarwin-net-through-57a501b3")
enum DecisionNET034EndpointFilterProbesComposeWithTarwin57A501B3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint-filter probes compose with tarwin-net through the same kind of layer-4 seam as packet filters (NET-026): `NetWorker.attachEndpointFilter(hookToken:endpoint:handler:)`, with no dependency on tarwin-probe. A chain belongs to one endpoint object, is bounded, runs in attachment order and stops at the first drop; it ends with its endpoint object. The handler sees the endpoint koid, the transport protocol, the flow identity and bounds-checked big-endian reads of the delivered IP packet (after reassembly, as the transport sees it). Delivery points: a segment for a connection is filtered before the connection processes it (so a dropped segment is neither acknowledged nor counted, and the peer's retransmission recovers it); a segment a listener matched is filtered by the listening endpoint and a drop consumes it with no reset and no other listener seeing it; a stream nobody accepted yet is still its listening endpoint's, and from accept on only the new endpoint's own filters apply; a datagram is filtered per matching mailbox after the entitlement check, and a drop is consumed without a port-unreachable; a raw or ICMP endpoint's copy is filtered without changing protocol demux; a packet captured for a tunnel endpoint is filtered after room for the whole capture is settled, and a dropped packet is consumed, never sent on the interface instead. ICMP errors folded into a connection or mailbox as error state are not packets delivered to the endpoint and are not filtered; a closing stream whose endpoint object was destroyed has no filter. With no attachment a worker's input path is unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §27.3 defines the endpoint-filter hook (a packet delivered to an endpoint; pass or drop) but not the delivery points, chain order, bound, the packet shape, or what a drop means to the transport. Filtering before transport processing makes a drop indistinguishable from loss, which every transport already recovers from; answering a filtered packet with a reset or an unreachable would reveal the filter and contradict "drop". Keying chains by endpoint keeps the cost of a delivery independent of other endpoints and their filters.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1937, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
