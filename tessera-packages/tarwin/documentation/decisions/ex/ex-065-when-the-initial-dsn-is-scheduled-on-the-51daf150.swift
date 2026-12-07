import DocKit

/// DocKit conversion of `EX-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-065 — When the initial DSN is scheduled on the initiating first subflow, it sends MP_CAPABLE…", path: "tarwin/decisions/ex/ex-065-when-the-initial-dsn-is-scheduled-on-the-51daf150")
enum DecisionEX065WhenTheInitialDsnIsScheduled51DAF150 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When the initial DSN is scheduled on the initiating first subflow, it sends MP_CAPABLE with the first payload mapping, negotiated checksum and both keys until a validated Data ACK confirms delivery. It reserves option space from the segment's MTU budget, retains the option across publication failure and TCP retransmission, and schedules an accompanying DATA_FIN separately.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.1 makes the initiator's key confirmation reliable and requires MP_CAPABLE on first data even if a pure ACK was already sent. MP_CAPABLE has no DATA_FIN flag, so combining the fin into that initial mapping would silently lose it. Initial scheduling onto joined subflows, TCP Fast Open and empty-stream close remain separate open cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 757, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
