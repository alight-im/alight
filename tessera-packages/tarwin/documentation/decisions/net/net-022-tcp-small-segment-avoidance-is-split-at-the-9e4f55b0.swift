import DocKit

/// DocKit conversion of `NET-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-022 — TCP small-segment avoidance is split at the exact write boundary.", path: "tarwin/decisions/net/net-022-tcp-small-segment-avoidance-is-split-at-the-9e4f55b0")
enum DecisionNET022TcpSmallSegmentAvoidanceIsSplit9E4F55B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP small-segment avoidance is split at the exact write boundary. Ordinary endpoint writes first enter kernel-owned output up to the SendBuffer budget; emission drains in whole effective-MSS flights while any payload is unacknowledged, with a small first flight allowed and NoDelay disabling the inhibition. MPTCP subflows keep one-shot exact sequence-span writes because DSS mappings bind those spans; their scheduler treats a Nagle refusal as retryable backpressure against the session-level send plane. TSO concatenation is likewise rounded to whole effective-MSS flights once payload is outstanding. The buffered backlog compacts geometrically as it drains so slice-prefix retention stays proportional to owned payload rather than to the whole historical write. Once bytes are accepted, an egress refusal is tracked separately from congestion or Nagle inhibition and is retried once per serialized network pass rather than completing acceptance into an untriggered buffer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 mandates RFC 9293 TCP but does not reconcile the Nagle algorithm with asynchronous endpoint writes or MPTCP's exact DSS sequence-span mappings. Socket acceptance cannot depend on acknowledgment timing, so ordinary writes become kernel-owned before transmission; mapping-carrying subflows cannot arbitrarily resegment buffered bytes, so session buffering above exact subflow writes is the narrow boundary that preserves both invariants.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1630, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
