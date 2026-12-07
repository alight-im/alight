import DocKit

/// DocKit conversion of `VM-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-057 — Section 24.3 lists virtio-net \"with offloads\"; the device offloaded only what the guest sends.", path: "tarwin/decisions/vm/vm-057-section-24-3-lists-virtio-net-with-offloads-b118074d")
enum DecisionVM057Section243ListsVirtioNetB118074D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.3 lists virtio-net "with offloads"; the device offloaded only what the guest sends. Toward the guest a profile may now offer `GUEST_CSUM`, `GUEST_TSO4` and `MRG_RXBUF`, and the KVM-hosted machine offers all three. A link is asked through `NetHost.receivePacket` with what the driver took (`NetRxOffer`) and may answer a frame whose transport checksum field holds the pseudo-header sum only (the device's header then says `NEEDS_CSUM`) and a TCP/IPv4 packet of many segments (`gso_type` TCPv4, the connection's segment size); a link that implements only `receiveFrame` is asked that way and gives whole frames. The NAT leaves the checksum of every TCP segment to a guest that took it and, to a guest that took large packets, sends as much of a connection's data as the guest's window and one IPv4 datagram hold. With mergeable buffers a packet is spread over as many receive chains as it needs, looked at first and taken together, so a packet the available chains cannot hold moves neither ring. A large packet the buffers cannot hold now (too few with mergeable buffers, one too small without) is divided by the device into plain segments with whole checksums and distinct IP identifications, the end-of-data flags on the last; the same division serves a link that hands a large or partial packet to a driver that took neither. A large packet that is not TCP over IPv4 with its checksum at the TCP header, or a partial checksum outside the frame, is dropped. UDP, IPv6 and ECN-marked large packets are not offered (the NAT carries no IPv6). The driver of a receive queue is told once per turn of the feed, after everything that turn gave it. Two NAT rules changed with this: `receiveFrame`/`receivePacket` never return a connection's segment longer than asked (a connection with no room for its segment stays due and is asked once per call), and a segment to the guest's own address that belongs to no connection is not answered.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio specification makes each bit optional but the section names offloads without a direction, and the receive side is where a NAT that terminates TCP gains most: it has the stream in memory, so summing and cutting it into MTU frames only for the guest to undo both is the cost removed. `NEEDS_CSUM` rather than `DATA_VALID` because a guest that forwards the packet must be able to finish it. Dividing in the device rather than waiting for buffers avoids depending on a driver that refills only after it received something, and keeps one path for drivers that took nothing. A default implementation of `receivePacket` keeps every other link (and the fuzz harness's) unchanged. The two NAT rules are the open `tvmm-nat` fuzz findings: a frame longer than asked would be cut or overrun by any reader other than the device, and a reset in the guest's own name is a frame no router sends.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        24.3, 24.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1922, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
