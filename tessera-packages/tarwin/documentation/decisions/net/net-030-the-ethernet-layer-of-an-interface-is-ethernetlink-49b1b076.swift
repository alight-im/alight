import DocKit

/// DocKit conversion of `NET-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-030 — The Ethernet layer of an interface is EthernetLink, one per interface and VLAN, between…", path: "tarwin/decisions/net/net-030-the-ethernet-layer-of-an-interface-is-ethernetlink-49b1b076")
enum DecisionNET030TheEthernetLayerOfAnInterface49B1B076 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Ethernet layer of an interface is `EthernetLink`, one per interface and VLAN, between the rings (Ethernet frames) and the worker (IP packets). Next hop: the destination when an on-link prefix, IPv6 link-local or IPv4 169.254/16 covers it, else the configured gateway, else for IPv6 the first router its advertisements announced; no candidate is `noRoute`. Up to three packets per unresolved next hop are held (256 packets over 64 next hops in total, the oldest of a full next hop giving way), for at most three seconds, after which the next hop is reported unreachable. Received unicast frames for another station, frames of another VLAN, doubly tagged frames and 802.1ad tags are dropped; a priority tag (identifier 0) counts as untagged; group-addressed frames pass to the IP layer, which decides membership. A received packet is cut to the length its IP header states unless the frame is a coalesced train. With the VLAN offload the 16-bit tag control value travels in the ring entry (`NetFrame` word 14, `NetFrameDone` word 9) under offload bit 16 and is absent from the frame bytes; an entry with a non-zero tag and no VLAN bit is invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 lists neighbor discovery and ARP and §21.4 lists VLAN among the offloads, but neither says where framing lives, how many packets wait on resolution, or how a tag crosses the ring. RFC 4861 section 7.2.2 requires holding at least one packet per neighbor and RFC 1122 section 2.3.2.2 recommends it for ARP; the limits bound memory an unanswering or hostile link can pin. Carrying the tag beside the frame is what tag-inserting hardware consumes, and refusing a tag without the bit keeps a driver that never negotiated the offload from being handed one. Dropping stacked tags is the safe reading until the spec asks for provider bridging.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1933, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
