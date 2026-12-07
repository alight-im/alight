import DocKit

/// DocKit conversion of `NET-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-031 — The multicast host state of NET-028 speaks IGMPv3 (RFC 3376) and MLDv2 (RFC 3810)…", path: "tarwin/decisions/net/net-031-the-multicast-host-state-of-net-028-speaks-e102a408")
enum DecisionNET031TheMulticastHostStateOfNetE102A408 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multicast host state of NET-028 speaks IGMPv3 (RFC 3376) and MLDv2 (RFC 3810), falling back per interface and family to IGMPv1, IGMPv2 or MLDv1 while a querier of that version has been heard within robustness × query interval + one query response interval (the querier's own robustness and interval once a version 3/2 query has stated them, else 2 and 125 s). Since an endpoint can only join a group from any source, a held group's filter is EXCLUDE of nothing: a join sends TO_EX({}) and a leave TO_IN({}), each robustness times with the repeats 0–1 s apart; a rejoin cancels a leave's repeats and the reverse; a version change cancels everything pending. A general answer is packed into reports no larger than 576 bytes (IPv4) or 1280 bytes (IPv6); a group-and-source answer names at most the 1024 sources asked. Every message carries Router Alert (IGMPv1 excepted), TTL or hop limit 1, and version 3/2 reports go to 224.0.0.22 / ff02::16 with no suppression. A query is acted on only if its checksum holds and, for MLD, it has hop limit 1, a Hop-by-Hop Router Alert and a link-local source. 224.0.0.1, ff02::1 and IPv6 groups of scope below link-local are never reported. The table of an interface outlives its last group while a leave is still repeating or an older querier is remembered.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 lists multicast without naming a protocol version. Version 3/2 is what current routers query with and what RFC 8504 section 5.10 requires of an IPv6 node; the previous version 2/1 state sent no Router Alert, which snooping switches and routers may require before reading a report, and read MLD only directly after the IPv6 header, so every real router's query (always behind a Hop-by-Hop header) was ignored and membership lapsed at the first query interval. The validation rules are those of RFC 3376 section 9 and RFC 3810 section 10, which keep an off-link or forged packet from silencing or flooding a host; the report size bound means no report depends on the link's MTU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1934, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
