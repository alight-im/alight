import DocKit

/// DocKit conversion of `NET-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-003 — Neighbor caches implement one RFC 4861-shaped reachability machine for both IPv6 ND and…", path: "tarwin/decisions/net/net-003-neighbor-caches-implement-one-rfc-4861-shaped-reachability-20b55523")
enum DecisionNET003NeighborCachesImplementOneRfc486120B55523 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Neighbor caches implement one RFC 4861-shaped reachability machine for both IPv6 ND and IPv4 ARP: incomplete multicast/broadcast resolution, reachable, stale, delay, bounded unicast probe and removal. STALE and PROBE mappings remain usable for transmission while their state machines age; upper-layer forward progress may refresh only an entry that already has a link address. A wire reply is evidence throughout INCOMPLETE or PROBE rather than only before the next retransmission deadline, because the attempt-bounded state machine owns liveness. Control-frame emission failure consumes that probe attempt fail-closed rather than treating an unsent probe as neutral evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.1 requires neighbor discovery and ARP but does not specify cache state behavior. RFC 4861 defines the IPv6 state machine; using the same bounded machinery for ARP avoids a second, weaker reachability design while preserving ARP's different wire format. Letting stale/probe mappings carry traffic is the RFC behavior and avoids blackholing healthy peers during aging, while refusing upper-layer proof during first resolution prevents unauthenticated data-path claims from creating link mappings. Fail-closed emission accounting prevents a probe that never reached the wire from extending a neighbor's life indefinitely.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 571, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
