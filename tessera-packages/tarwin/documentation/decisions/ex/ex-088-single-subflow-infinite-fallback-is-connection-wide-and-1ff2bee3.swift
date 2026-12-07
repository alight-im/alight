import DocKit

/// DocKit conversion of `EX-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-088 — Single-subflow infinite fallback is connection-wide and irreversible.", path: "tarwin/decisions/ex/ex-088-single-subflow-infinite-fallback-is-connection-wide-and-1ff2bee3")
enum DecisionEX088SingleSubflowInfiniteFallbackIsConnection1FF2BEE3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Single-subflow infinite fallback is connection-wide and irreversible. The outbound infinite mapping anchors at the current data-acknowledged position, uses length zero with a zero checksum, rides data or FIN segments until one carrier is TCP-acknowledged, and then ends all MPTCP signaling. An unsolicited inbound MP_FAIL first owes one reverse MP_FAIL naming the reverse stream's current unsent position; an inbound MP_FAIL answering our own checksum failure does not. Inbound infinite mappings re-establish linear sequence truth after checksum failure, map subsequent plain-TCP payload and FIN into the session stream, stop outbound Data ACKs, and make subflow acknowledgments alone settle the send buffer. Once fallback begins, new joins are refused even if the surviving subflow later dies.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.7 requires the infinite-mapping exchange, reverse MP_FAIL, subflow-ACK send-buffer semantics and a permanent regular-TCP fallback, but does not specify how the final mapping survives loss or which reverse sequence number an unsolicited response names. Repeating one immutable mapping until subflow acknowledgment is the loss-safe form of the required final signal; the first unsent reverse position is the only boundary that does not invent a reverse checksum failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 780, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
