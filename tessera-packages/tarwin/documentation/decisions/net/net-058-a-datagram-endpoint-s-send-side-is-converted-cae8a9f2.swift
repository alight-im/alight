import DocKit

/// DocKit conversion of `NET-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-058 — A datagram endpoint's send side is converted to the kernel profile.", path: "tarwin/decisions/net/net-058-a-datagram-endpoint-s-send-side-is-converted-cae8a9f2")
enum DecisionNET058ADatagramEndpointSSendSideCAE8A9F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A datagram endpoint's send side is converted to the kernel profile. The packets an endpoint holds until its interface takes them are in `DatagramEgressRing`: packet bytes in one byte ring the owner supplies and an eight-word record per packet (start, length and ports, hop count, DSCP, family and path MTU, both addresses, transmit time) in its words. A sender reserves a packet (`reserve`, which answers `.invalid` or `.tooLarge` for a datagram the path can never carry and `.noRoom` for a ring short of a slot or of bytes under the endpoint's send budget), writes the payload in as many pieces as it has (`write`) and commits; `commit` writes the IP and UDP headers in front of the payload with the software checksum accumulated over the pieces (a piece starting at an odd offset adds its sum byte-swapped, RFC 1071). Nothing is held before commit, a commit short of the reserved payload is refused, and a reservation made before the ring last changed is refused. A packet may lie in two pieces at the wrap and is handed to the interface as such (`HeldPacket`). The path is stored beside the packet so the egress filter is asked again at publish from the record, not by parsing the packet. Fragments sent with `More` are `DatagramCork`, an inline value (destination as `NetAddress`, port, length) whose bytes the owner passes on each call. `DatagramEgress` and the mailbox's cork bytes are the growing forms the mailbox uses until it is converted; they grow the bytes on demand up to the send budget.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 puts UDP in the kernel; the kernel profile requires fixed storage (NET-036). The old queue held an array per packet and built each packet by joining the cork, the caller's spans and the headers into fresh arrays (three copies and at least two allocations a datagram). Writing through a reservation makes a send one copy of the payload with no allocation, and makes the bytes held exactly the send budget. The checksum is always computed in software, as the queue it replaces did.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 21.2, 8.2, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1961, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
