import DocKit

/// DocKit conversion of `EX-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-055 — A session-mode DSS Data ACK is only committed to a subflow's expansion reference after…", path: "tarwin/decisions/ex/ex-055-a-session-mode-dss-data-ack-is-only-5fd04c55")
enum DecisionEX055ASessionModeDssDataAck5FD04C55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A session-mode DSS Data ACK is only committed to a subflow's expansion reference after the session send plane accepts it. The send plane rejects acknowledgments beyond its highest position ever assigned to a subflow, including DATA_FIN; standalone TCP-mode multipath checks against its own sent sequence position. Sequence comparisons use wrap-aware deltas.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.3.2 makes Data ACK cumulative acknowledgment of transmitted connection data. Trusting an out-of-range ACK as the next expansion reference can permanently suppress later valid acknowledgments, and accepting positions that only exist in the unscheduled application buffer can discard bytes the peer never received.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 747, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
