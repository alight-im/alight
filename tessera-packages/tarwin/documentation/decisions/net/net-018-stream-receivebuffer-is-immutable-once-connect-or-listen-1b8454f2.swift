import DocKit

/// DocKit conversion of `NET-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-018 — Stream ReceiveBuffer is immutable once connect or listen has fixed the TCP receive ring…", path: "tarwin/decisions/net/net-018-stream-receivebuffer-is-immutable-once-connect-or-listen-1b8454f2")
enum DecisionNET018StreamReceivebufferIsImmutableOnceConnect1B8454F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Stream ReceiveBuffer is immutable once connect or listen has fixed the TCP receive ring and window scaling, while SendBuffer is a dynamic application-payload occupancy budget. Ordinary TCP counts each byte once across unacknowledged flights, staged output and deferred zero-window payload; MPTCP counts unfreed connection-level send-plane bytes once for the whole session. Listener-configured buffer values are template state inherited once by each accepted stream. A shrink never discards accepted bytes and only refuses fresh admission until acknowledgment drains the excess.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15 exposes endpoint byte budgets but does not separate handshake-fixed receive memory from dynamic send backpressure or define MPTCP aggregation. TCP window scaling makes receive capacity wire-bound at synchronization, so post-handshake resizing cannot be represented honestly. Counting application payload once avoids retransmission duplication and prevents multiple subflows from silently multiplying one endpoint budget, while nondestructive shrink preserves TCP exactly-once delivery and uses ordinary write backpressure rather than packet loss.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1422, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
