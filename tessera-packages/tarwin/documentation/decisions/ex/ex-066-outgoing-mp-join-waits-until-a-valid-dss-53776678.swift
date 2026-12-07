import DocKit

/// DocKit conversion of `EX-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-066 — Outgoing MP_JOIN waits until a valid DSS has arrived on the initial path.", path: "tarwin/decisions/ex/ex-066-outgoing-mp-join-waits-until-a-valid-dss-53776678")
enum DecisionEX066OutgoingMpJoinWaitsUntilA53776678 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Outgoing MP_JOIN waits until a valid DSS has arrived on the initial path. A validated Data ACK or a complete in-order DSS mapping establishes this fact; an out-of-range Data ACK and an MP_CAPABLE data mapping do not. While the initiator's first mapping is still required, scheduling holds its initial DSN for the first subflow, including across rejected egress; a validated key-confirming Data ACK or successful publication releases the restriction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.1 forbids new subflows before a DSS traverses the original path, and the initial data-bearing MP_CAPABLE conveys the key and its implicit initial DSN. A joined subflow must not claim that DSN first while key delivery remains unconfirmed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 758, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
