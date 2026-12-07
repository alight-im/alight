import DocKit

/// DocKit conversion of `EX-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-086 — A published single-subflow MP_FAIL ACK remains live state and retransmits with doubling…", path: "tarwin/decisions/ex/ex-086-a-published-single-subflow-mp-fail-ack-remains-f8d26c14")
enum DecisionEX086APublishedSingleSubflowMpFailF8D26C14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A published single-subflow MP_FAIL ACK remains live state and retransmits with doubling TCP-RTO backoff capped at 60 seconds until a valid inbound MP_FAIL or subflow teardown ends the exchange. Egress refusal returns it to immediate publication state rather than consuming a network retry. Any valid inbound MP_FAIL is sufficient proof because RFC 8684 requires the receiver of MP_FAIL to answer in the reverse direction and the fallback is connection-wide.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.7 requires the reverse-direction MP_FAIL response during single-subflow fallback but gives no standalone reliability mechanism for the pure-ACK signal. Retransmission preserves that required exchange across loss; backoff prevents a broken path from turning the serialized pump into a tight control loop.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 778, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
