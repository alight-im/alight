import DocKit

/// DocKit conversion of `NET-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-028 — Endpoint multicast membership drives the interface's IGMPv2/MLDv1 host state.", path: "tarwin/decisions/net/net-028-endpoint-multicast-membership-drives-the-interface-s-bfbe9ca0")
enum DecisionNET028EndpointMulticastMembershipDrivesTheInterfaceBFBE9CA0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint multicast membership drives the interface's IGMPv2/MLDv1 host state. `NetWorker.joinGroup`/`leaveGroup` go through the pump, which counts the endpoints holding each group per interface: the first holder causes the unsolicited report (repeated once after one second), the last holder's leave, or its endpoint's destruction, causes the leave message. A policy revocation (NET-027) drops the membership without a leave message. Host state is one table per interface and family. Reports carry the primary IPv4 address or the IPv6 link-local address, or the unspecified address before the interface has one, and follow address changes. The worker services owed reports each pass and includes the earliest one in its wake deadline. Query-response delays come from the worker's entropy source and are clamped to the query's maximum response time. Groups are indexed by address and the timer reads nothing before its earliest deadline.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 lists multicast without saying who reports membership. Before this the endpoint option changed only endpoint state, so no router would forward a joined group. Counting holders keeps one endpoint's leave from cutting delivery to another. The clamp matters because a delay beyond the bound, or one that overflows the clock, came from a packet any link neighbor can send. The previous table was keyed by interface alone, so the second family joined on an interface reused the first family's state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1931, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
