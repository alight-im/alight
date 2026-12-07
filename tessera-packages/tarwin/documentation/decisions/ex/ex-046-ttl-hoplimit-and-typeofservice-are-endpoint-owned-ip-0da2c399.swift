import DocKit

/// DocKit conversion of `EX-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-046 — Ttl/HopLimit and TypeOfService are endpoint-owned IP emission state for streams as well as datagrams.", path: "tarwin/decisions/ex/ex-046-ttl-hoplimit-and-typeofservice-are-endpoint-owned-ip-0da2c399")
enum DecisionEX046TtlHoplimitAndTypeofserviceAreEndpoint0DA2C399 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ttl/HopLimit and TypeOfService are endpoint-owned IP emission state for streams as well as datagrams. Values set before connect are part of the initial path; mutation on a live stream changes every later segment and, for MPTCP, every attached subflow. TypeOfService carries only the six DSCP bits: the two ECN bits remain owned by congestion control and are combined with DSCP at encode time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2 names the endpoint options but does not define stream/datagram scope or interaction with ECN. Socket semantics make hop and marking state mutable endpoint properties; RFC 3168/8200 field layout requires composition rather than overwriting either half of the traffic class.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 737, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
