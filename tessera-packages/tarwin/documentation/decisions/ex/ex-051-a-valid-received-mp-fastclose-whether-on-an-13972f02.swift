import DocKit

/// DocKit conversion of `EX-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-051 — A valid received MP_FASTCLOSE, whether on an ACK or RST, immediately marks the session…", path: "tarwin/decisions/ex/ex-051-a-valid-received-mp-fastclose-whether-on-an-13972f02")
enum DecisionEX051AValidReceivedMpFastcloseWhether13972F02 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A valid received MP_FASTCLOSE, whether on an ACK or RST, immediately marks the session reset, rejects later data, and schedules an ordinary TCP RST on each still-live subflow. A subflow already reset by the incoming RST does not receive a reset in response. Publication backpressure retains each pending reset until it is emitted; endpoint reads, writes, info and readiness see the session reset without waiting for publication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.5 requires the receiver to close the connection and reset its subflows. Input has no egress callback, so immediate endpoint termination and retryable per-subflow egress preserve both the protocol obligation and backpressure ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 742, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
