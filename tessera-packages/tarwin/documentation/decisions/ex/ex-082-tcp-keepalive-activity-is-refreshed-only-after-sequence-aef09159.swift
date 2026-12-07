import DocKit

/// DocKit conversion of `EX-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-082 — TCP keepalive activity is refreshed only after sequence, timestamp and ACK validation…", path: "tarwin/decisions/ex/ex-082-tcp-keepalive-activity-is-refreshed-only-after-sequence-aef09159")
enum DecisionEX082TcpKeepaliveActivityIsRefreshedOnlyAEF09159 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP keepalive activity is refreshed only after sequence, timestamp and ACK validation, and starts at establishment or passive acceptance. Unacceptable segments leave the idle deadline and unanswered-probe count unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A packet with the right tuple but unacceptable TCP state is not evidence that the peer answered a keepalive probe; accepting it as such can indefinitely prevent the failure detection required by RFC 1122 section 4.2.3.6.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 774, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
