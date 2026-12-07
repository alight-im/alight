import DocKit

/// DocKit conversion of `NET-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-024 — Sender silly-window avoidance is exact byte-window state independent of, and complementary to, Nagle.", path: "tarwin/decisions/net/net-024-sender-silly-window-avoidance-is-exact-byte-window-b6894844")
enum DecisionNET024SenderSillyWindowAvoidanceIsExactB6894844 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sender silly-window avoidance is exact byte-window state independent of, and complementary to, Nagle. Usable window U is the peer's latest advertised window minus every unacknowledged sequence unit, so SACK or loss recovery can lower congestion occupancy without ever expanding the receiver's hard sequence-space bound. Kernel-owned buffered output emits when a full effective-MSS segment fits, when the pushed queued amount wholly fits under Nagle's no-outstanding-data condition, when at least one half of Max(SND.WND) fits (rounded up to a whole byte), or when the bounded 200 ms override timeout has fired; a fired override remains latched until emission proves that congestion or Nagle no longer blocks it. TCP_NODELAY removes only the bracketed Nagle conditions, never the window arithmetic. Exact one-shot writes that cannot pass rules 1–3 remain outside TCP as retryable backpressure rather than acquiring a hidden resegmentation boundary; a repeated exact offer becomes admissible after the same override interval, but no timer is armed for emission because unaccepted bytes are not kernel-owned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 9293 makes sender SWS avoidance mandatory but does not reconcile it with asynchronous kernel-owned endpoint writes, MPTCP's exact DSS sequence-span writes, or TCP_NODELAY. The RFC states that the bracketed conditions are imposed by Nagle, so disabling Nagle removes only those conditions; SYN/FIN control units still count in U, but only payload counts as outstanding data for that Nagle quiescence, preserving Fast Open server data before the final ACK. Two hundred milliseconds is inside its 0.1–1.0 second override range and matches the existing corking timescale. Latching the override is necessary because the timeout overrides SWS, not congestion control or Nagle; otherwise a blocked first override could be rearmed forever. Treating receiver-window space as hard sequence space fixes the root confusion between congestion recovery occupancy and the peer's advertised right edge.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1666, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
