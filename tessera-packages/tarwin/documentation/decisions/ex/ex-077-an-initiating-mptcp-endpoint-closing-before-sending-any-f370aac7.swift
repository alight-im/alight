import DocKit

/// DocKit conversion of `EX-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-077 — An initiating MPTCP endpoint closing before sending any data repeats its MP_CAPABLE ACK…", path: "tarwin/decisions/ex/ex-077-an-initiating-mptcp-endpoint-closing-before-sending-any-f370aac7")
enum DecisionEX077AnInitiatingMptcpEndpointClosingBeforeF370AAC7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An initiating MPTCP endpoint closing before sending any data repeats its MP_CAPABLE ACK and sends a TCP probe one sequence position before SND.UNA, retrying until a validated Data ACK confirms the keys. Only then does it send DATA_FIN; retries respect egress backpressure, the retry budget and TCP user timeout.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.1 requires reliable delivery of the initiator's keys, but an empty stream has no first data packet to carry their retransmission. The standard TCP out-of-window probe elicits an ACK without inventing data or sending a DATA_FIN to an unconfirmed listener.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 769, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
