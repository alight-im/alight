import DocKit

/// DocKit conversion of `EX-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-048 — Multipath EndpointInfo byte counters are session-surface application totals, not sums…", path: "tarwin/decisions/ex/ex-048-multipath-endpointinfo-byte-counters-are-session-surface-0439001e")
enum DecisionEX048MultipathEndpointinfoByteCountersAreSession0439001E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Multipath EndpointInfo byte counters are session-surface application totals, not sums of subflow TCP counters. bytesSent increments once when session write accepts payload, before scheduler assignment; bytesReceived increments only when endpoint read consumes ordered session payload. Subflow retransmission, scheduling redundancy, pipe-internal draining and per-subflow receive-window consumption are invisible. The tuple comes from the leading subflow, but a surviving established subflow keeps the endpoint connected after that subflow fails; DATA_FIN, not a subflow FIN, marks session receive EOF. The snapshot subflow count is the live session attachment cardinality.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2 names endpoint byte counters but MPTCP does not define which layer owns them. Session-level application payload is the only non-double-counting meaning: subflow TCP counters include transport movement and pipe consumption that the endpoint never performed. Session-level state must also survive an individual subflow failure and report the connection-level end of input.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 739, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
