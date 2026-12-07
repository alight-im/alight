import DocKit

/// DocKit conversion of `EX-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-111 — AccECN path probing reserves one padded full byte-counter option inside the MTU segment…", path: "tarwin/decisions/ex/ex-111-accecn-path-probing-reserves-one-padded-full-byte-e97ef287")
enum DecisionEX111AccecnPathProbingReservesOnePaddedE97EF287 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AccECN path probing reserves one padded full byte-counter option inside the MTU segment budget for the active client's first data segment, because the pure handshake ACK is unreliable. That first data repeats the probe; a retransmission overlapping the probe span omits the option as possible middlebox-loss evidence. Incorrectly zeroed initial EE0B or EE1B fields make the sender ignore incoming byte-counter options for the half-connection, while positive ECEB feedback with no reconciled CE packet-counter advance disables ECN-capable sending for that half-connection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 9768 requires first-data path probing, retransmission fallback, zeroing detection and ACE/byte-counter consistency enforcement, but does not define how implementations reserve option space without exceeding the path MTU. Reserving the padded full option in the sender's segment budget is the narrowest rule: it shrinks only payload segmentation, never drops mandatory feedback silently, and leaves the byte-oriented congestion window unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 901, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
