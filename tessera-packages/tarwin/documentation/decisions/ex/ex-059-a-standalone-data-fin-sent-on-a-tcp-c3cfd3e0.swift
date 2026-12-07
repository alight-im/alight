import DocKit

/// DocKit conversion of `EX-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-059 — A standalone DATA_FIN sent on a TCP FIN remains subflow-unacknowledged until the peer…", path: "tarwin/decisions/ex/ex-059-a-standalone-data-fin-sent-on-a-tcp-c3cfd3e0")
enum DecisionEX059AStandaloneDataFinSentOnC3CFD3E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A standalone DATA_FIN sent on a TCP FIN remains subflow-unacknowledged until the peer acknowledges that TCP FIN; a DATA_FIN attached to payload needs only the TCP acknowledgment of its payload span. Fully TCP-acknowledged mapping entries are removed when reported, without retaining a permanent set of previously used 32-bit subflow sequence numbers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.3.2 requires both subflow and connection-level acknowledgment for buffer release. A standalone TCP FIN consumes subflow sequence space, whereas the DATA_FIN position riding payload does not. Retaining old sequence numbers indefinitely leaks memory and suppresses legitimate acknowledgment reports when TCP sequence space wraps.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 751, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
