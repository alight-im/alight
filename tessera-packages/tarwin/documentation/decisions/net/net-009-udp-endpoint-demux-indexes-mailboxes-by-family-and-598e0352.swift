import DocKit

/// DocKit conversion of `NET-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-009 — UDP endpoint demux indexes mailboxes by family and destination port, validates and…", path: "tarwin/decisions/net/net-009-udp-endpoint-demux-indexes-mailboxes-by-family-and-598e0352")
enum DecisionNET009UdpEndpointDemuxIndexesMailboxesBy598E0352 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UDP endpoint demux indexes mailboxes by family and destination port, validates and checksums one inbound datagram once at the pump boundary, and scans only the per-key registration-order candidate list. ICMP error demux uses the quoted original packet's family for that lookup and treats an all-zero local binding as the same wildcard input semantics as ordinary UDP receive.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21 requires kernel fast-path transport and multicast replication, while the workspace performance rule forbids input whose cost grows with unrelated endpoints. Family+port is the coarsest key that never changes matching semantics: endpoints differing in either fact certainly ignore the packet, while overlapping same-key bindings still need registration-order scanning for unicast first-match and multicast replication. Validating once avoids multiplying checksum cost by replication fanout. The quoted packet, not the ICMP carrier, determines which endpoint family an error concerns, and all-zero is already the package's family unspecified bind rather than a wire source or exact destination.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 575, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
