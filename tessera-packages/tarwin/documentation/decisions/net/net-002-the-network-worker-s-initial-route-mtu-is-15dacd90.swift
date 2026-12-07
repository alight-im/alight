import DocKit

/// DocKit conversion of `NET-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-002 — The network worker's initial route MTU is the composition-selected link MTU for its…", path: "tarwin/decisions/net/net-002-the-network-worker-s-initial-route-mtu-is-15dacd90")
enum DecisionNET002TheNetworkWorkerSInitialRoute15DACD90 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The network worker's initial route MTU is the composition-selected link MTU for its interface generation, proven inside the driver's registered range and within the 65535-byte non-jumbogram IP packet representation at worker construction. Registration-based construction carries the same generation's RSS shape, loopback kind and checksum/UDP-segmentation capabilities with it; a multi-queue hardware registration without enough RSS evidence is refused, and a checksum receive report outside the negotiated checksum capability is ignored in favor of software validation, and a coalesced UDP receive report outside the negotiated segmentation capability drops rather than being reinterpreted. Path MTU discovery may lower a route later but never mutates the link fact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.4 makes interface capabilities and queue shape driver-registration facts but does not fix their composition handoff. Carrying them as one epoch-scoped construction decision prevents MTU, steering and offload state from drifting apart, while fail-closed treatment of malformed capability evidence preserves wire validity without adding policy to the packet mechanism. The implementation supports ordinary IPv4/IPv6 packets, not IPv6 jumbograms, so 65535 is the largest representable MTU independent of driver range.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 570, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
