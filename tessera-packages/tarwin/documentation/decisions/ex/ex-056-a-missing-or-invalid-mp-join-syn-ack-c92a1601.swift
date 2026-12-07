import DocKit

/// DocKit conversion of `EX-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-056 — A missing or invalid MP_JOIN SYN/ACK proof blocks active-subflow writes and schedules a…", path: "tarwin/decisions/ex/ex-056-a-missing-or-invalid-mp-join-syn-ack-c92a1601")
enum DecisionEX056AMissingOrInvalidMpJoinC92A1601 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A missing or invalid MP_JOIN SYN/ACK proof blocks active-subflow writes and schedules a TCP RST with permanent MP_TCPRST reason 1. Refused publication retains the reset and arms an immediate retry; local teardown follows successful publication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.2 requires closing the subflow on a missing MP_JOIN or invalid HMAC and recommends an MPTCP-specific reason. Input has no transmit callback, so the pump must retain the wire obligation across backpressure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 748, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
