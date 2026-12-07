import DocKit

/// DocKit conversion of `EX-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-068 — TFO bytes acknowledged with the SYN remain outside MPTCP data sequence space.", path: "tarwin/decisions/ex/ex-068-tfo-bytes-acknowledged-with-the-syn-remain-outside-1a89096a")
enum DecisionEX068TfoBytesAcknowledgedWithTheSyn1A89096A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TFO bytes acknowledged with the SYN remain outside MPTCP data sequence space. Session adoption transfers the unread prefix and prior application counters, shifts the subflow mapping bases past accepted TFO bytes, and registers any unacknowledged SYN suffix as the first mapped flight before scheduling further data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 Appendix B excludes accepted TFO data from DSS and requires an unaccepted suffix to be mapped on retransmission. Preserving both the prefix and existing send flight across automatic adoption prevents loss, duplication and misnumbered mappings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 760, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
