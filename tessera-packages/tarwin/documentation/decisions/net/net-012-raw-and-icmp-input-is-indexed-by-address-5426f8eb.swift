import DocKit

/// DocKit conversion of `NET-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-012 — Raw and ICMP input is indexed by address family, interface generation, transport…", path: "tarwin/decisions/net/net-012-raw-and-icmp-input-is-indexed-by-address-5426f8eb")
enum DecisionNET012RawAndIcmpInputIsIndexed5426F8EB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Raw and ICMP input is indexed by address family, interface generation, transport protocol and bound local address. The four exact/wildcard protocol/local buckets each retain registration ordinals and are merge-visited in that order, so copy taps see only candidate endpoints while overlapping binds preserve worker binding order. Raw IPv6 payload views use the validated extension-chain parser: endpoint units begin after skippable Hop-by-Hop/Destination options, never at the fixed byte-40 extension header.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21 raw endpoints are kernel fast-path objects. Scanning every raw mailbox for each packet makes input cost grow with unrelated endpoints, while treating byte 40 as transport corrupts both the protocol selector and payload boundary for extension-carried packets. Tuple indexing is exact because raw protocol, kind, interface, epoch and local address are immutable mailbox binding facts; registration ordinals preserve the only ordering semantics copy taps expose. Extension headers are part of IP, not the raw endpoint unit, so the shared RFC 8200 chain parser is the single authority for where transport begins.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 578, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
