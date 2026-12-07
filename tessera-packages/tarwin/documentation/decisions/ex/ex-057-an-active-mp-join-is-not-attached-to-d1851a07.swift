import DocKit

/// DocKit conversion of `EX-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-057 — An active MP_JOIN is not attached to its session or allowed to send data until its…", path: "tarwin/decisions/ex/ex-057-an-active-mp-join-is-not-attached-to-d1851a07")
enum DecisionEX057AnActiveMpJoinIsNotD1851A07 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An active MP_JOIN is not attached to its session or allowed to send data until its proof-bearing third ACK has been published and acknowledged. The proof is retransmitted with bounded TCP-style backoff until confirmation or timeout. An accepted passive join schedules an ACK immediately and re-ACKs valid repeated proofs. If the confirming ACK also carries data or FIN, the active side confirms and attaches first, leaves that segment unacknowledged, and relies on TCP retransmission after session adoption.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.2 requires reliable delivery of the initiator's proof, a responder ACK, and no data in PRE_ESTABLISHED. The TCP input path cannot attach a session while it holds the connection mutation, so deferring any piggybacked data preserves ordering without admitting unmapped bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 749, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
