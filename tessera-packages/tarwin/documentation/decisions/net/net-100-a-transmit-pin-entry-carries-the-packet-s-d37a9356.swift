import DocKit

/// DocKit conversion of `NET-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-100 — A transmit pin entry carries the packet's 802.1Q tag beside its checksum/segmentation…", path: "tarwin/decisions/net/net-100-a-transmit-pin-entry-carries-the-packet-s-d37a9356")
enum DecisionNET100ATransmitPinEntryCarriesTheD37A9356 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A transmit pin entry carries the packet's 802.1Q tag beside its checksum/segmentation request and scatter shape (`tarwin-net/Sources/TarwinNet/TxPins.swift`, compiled by `check-kernel-profile.sh`). Both contiguous and scatter drains of `TxBridge` and the hosted `NetTxBridge` hand the exact flow, offload bits, segment size and VLAN tag to their synchronous transmit closure; publishing still validates nothing the interface did not negotiate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 makes checksum, segmentation, receive coalescing and VLAN offloads part of the interface contract. The queue already accepted those facts in `TxPacket`, but dropping them at dispatch would make a driver either scan bytes it must not trust or silently lose the negotiated hardware operation. Keeping them in the pin table costs one word per outstanding packet and no dispatch-time growth; `TxBridgeTests` and `NetTxBridgeTests` verify exact copy and scatter metadata through publication, fair queueing and drain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1999, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
