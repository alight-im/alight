import DocKit

/// DocKit conversion of `NET-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-023 — TCP delayed acknowledgments are a bounded policy layered over immediate-ACK mechanism.", path: "tarwin/decisions/net/net-023-tcp-delayed-acknowledgments-are-a-bounded-policy-layered-7579e4dd")
enum DecisionNET023TcpDelayedAcknowledgmentsAreABounded7579E4DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP delayed acknowledgments are a bounded policy layered over immediate-ACK mechanism. `TcpConnection` keeps zero delay as its compatibility default; NetWorker-created streams and listener promotions inherit a positive nanosecond delay strictly below RFC 1122's 500 ms ceiling. Only contiguous payload input is eligible: the first segment may wait, the second is due immediately, while out-of-order input, FIN/control events, PAWS/challenge responses and receive-window reads acknowledge immediately. Any successfully emitted ACK-carrying segment discharges a pending delayed acknowledgment by piggybacking it. Vectored endpoint sends are accepted as one batch and drained once so buffer boundaries do not look like separate Nagle writes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 mandates RFC 9293 TCP but does not choose the delay, nor does it reconcile delayed acknowledgments with Tarwin's microsecond-scale loopback target or asynchronous vectored endpoint writes. Keeping the delay compositional preserves exact low-level transport control while making the kernel composition conforming; piggybacking preserves latency for request-response traffic. Batching before emission is the root fix for a vector boundary otherwise defeating Nagle coalescing and creating an avoidable delayed-ACK/Nagle stall.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1635, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
