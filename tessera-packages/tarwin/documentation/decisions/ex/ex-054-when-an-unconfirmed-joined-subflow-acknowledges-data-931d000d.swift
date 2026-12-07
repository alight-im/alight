import DocKit

/// DocKit conversion of `EX-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-054 — When an unconfirmed joined subflow acknowledges data without a DSS Data ACK, or the…", path: "tarwin/decisions/ex/ex-054-when-an-unconfirmed-joined-subflow-acknowledges-data-931d000d")
enum DecisionEX054WhenAnUnconfirmedJoinedSubflowAcknowledges931D000D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When an unconfirmed joined subflow acknowledges data without a DSS Data ACK, or the initial subflow does so after any joined subflow has been added, the session immediately removes the affected subflow from scheduling and reinjects data not yet Data-ACKed. The subflow remains bound until a TCP RST carrying permanent MP_TCPRST reason 6 is published; egress backpressure retries that reset before ordinary output.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.7 requires closure of a joined subflow, permits initial-subflow fallback only before additional subflows are added, and recommends the middlebox-interference reason. Removing the binding before attempting the reset would strand the required wire signal; retaining scheduler ownership, conversely, could send more data on the unusable path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 746, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
