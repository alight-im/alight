import DocKit

/// DocKit conversion of `EX-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-067 — Listener promotion pumps the newly accepted connection after session adoption and accept notification.", path: "tarwin/decisions/ex/ex-067-listener-promotion-pumps-the-newly-accepted-connection-0d2015ff")
enum DecisionEX067ListenerPromotionPumpsTheNewlyAccepted0D2015FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Listener promotion pumps the newly accepted connection after session adoption and accept notification. An ACK rejected by the egress queue retains its obligation and arms an immediate retry deadline; successful piggybacked output clears that retry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The final handshake ACK can carry the first data mapping or MP_JOIN proof. Its Data ACK or join confirmation must not wait for an unrelated timer or a retransmission, and a full egress queue must not strand the response.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 759, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
