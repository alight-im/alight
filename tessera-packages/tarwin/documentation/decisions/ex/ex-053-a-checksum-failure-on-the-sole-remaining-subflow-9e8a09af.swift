import DocKit

/// DocKit conversion of `EX-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-053 — A checksum failure on the sole remaining subflow schedules an ACK carrying MP_FAIL with…", path: "tarwin/decisions/ex/ex-053-a-checksum-failure-on-the-sole-remaining-subflow-9e8a09af")
enum DecisionEX053AChecksumFailureOnTheSole9E8A09AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A checksum failure on the sole remaining subflow schedules an ACK carrying MP_FAIL with the exact failing DSN; the subflow stays open and failed payload remains withheld. This applies to a joined subflow as well as the initial one. Publication failure leaves the ACK pending ahead of ordinary subflow output. The sender, not the checksum receiver, must decide whether outstanding data permits an infinite mapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.7 specifies an MP_FAIL ACK when there is one path and reserves the contiguity decision to the sender. A joined subflow can be the sole remaining path after earlier paths fail, so its origin does not change the receiver's signaling obligation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 745, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
