import DocKit

/// DocKit conversion of `NET-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-101 — Referenced scatter/gather Ethernet transmission keeps the contiguous IP/transport…", path: "tarwin/decisions/net/net-101-referenced-scatter-gather-ethernet-transmission-keeps-the-b7962a12")
enum DecisionNET101ReferencedScatterGatherEthernetTransmissionKeepsB7962A12 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Referenced scatter/gather Ethernet transmission keeps the contiguous IP/transport header the worker already emitted beside its DMA vectors (`NetWorker.referencedTransmitPacket`) and resolves it through `NetTxBridge.drainScatter(at:congested:link:…)`. The driver receives a `LinkScatterFrame`: contiguous Ethernet header, original vectors, flow and exact offload metadata. While neighbor resolution is unresolved the referenced packet stays in the fair queue; no payload bytes are copied or exposed to the bridge.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires referenced sends to stay zero-copy, while §21.1 requires neighbor resolution and Ethernet framing. The payload vectors alone do not contain CPU-readable addresses and an Ethernet header is not part of the IP packet train, so resolution needs the header fact the worker had when it emitted the packet. Retaining only that small header preserves zero-copy payload transmission, keeps unresolved packets fairly queued rather than dropping UDP, and gives ring composition one canonical shape instead of every driver reimplementing link scatter assembly. `NetTxBridgeTests` exercise direct multicast composition and ARP resolution followed by transmission.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2000, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
