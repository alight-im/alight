import DocKit

/// DocKit conversion of `NET-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-025 — IPv4-mapped dual-stack endpoints keep IPv4-mapped addresses strictly at the endpoint surface.", path: "tarwin/decisions/net/net-025-ipv4-mapped-dual-stack-endpoints-keep-ipv4-mapped-32ef221e")
enum DecisionNET025Ipv4MappedDualStackEndpointsKeep32EF221E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IPv4-mapped dual-stack endpoints keep IPv4-mapped addresses strictly at the endpoint surface. Creation DualStack or pre-bind IpV6Only(false) admits ::ffff/96 connect, send, bind and peer spellings on IPv6 TCP/UDP endpoints; those tuples normalize to IPv4 wire tuples, while all emitted peer/source/endpoint tuples map back to ::ffff/96 for that endpoint. A dual-stack wildcard owns both the IPv6 and IPv4 wildcard port namespaces; exact mapped bindings own only the IPv4 tuple and cannot source native IPv6 traffic. Passive TCP uses a private IPv4 shadow listener canonicalized into the primary listener's accept queue, while UDP demux indexes one mailbox under both families. IpV6Only is pre-bind state and rejects mutation after a tuple exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2 defines DualStack and IpV6Only but does not specify mapped-address ownership or transport representation. RFC 4291 reserves the mapped form for representation rather than IPv6 wire transmission, so normalizing before route/source selection is the only behavior that cannot emit invalid native IPv6 traffic. Cross-family port ownership is required for the socket-visible meaning of one dual-stack endpoint; shadow/index composition preserves the wire-family parsers unchanged instead of weakening their exact tuple validation. Split listener backlog is a bounded implementation consequence of exact wire-family listener objects and is documented rather than hidden.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 743, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
