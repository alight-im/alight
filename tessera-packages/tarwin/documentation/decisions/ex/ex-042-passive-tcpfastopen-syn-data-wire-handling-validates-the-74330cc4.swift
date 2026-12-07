import DocKit

/// DocKit conversion of `EX-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-042 — Passive TcpFastOpen SYN-data wire handling validates the server cookie before consuming payload.", path: "tarwin/decisions/ex/ex-042-passive-tcpfastopen-syn-data-wire-handling-validates-the-74330cc4")
enum DecisionEX042PassiveTcpfastopenSynDataWireHandling74330CC4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Passive TcpFastOpen SYN-data wire handling validates the server cookie before consuming payload. A valid cookie acknowledges only the retained prefix that fits receive capacity; that prefix is stored as contiguous initial receive bytes at handshake promotion. Invalid, expired, absent or stripped cookies leave SYN data unacknowledged, so the peer retransmits it after the ordinary handshake. Cookie-request SYN/ACKs carry the issued cookie, while retransmitted SYN/ACKs omit Fast Open options for middlebox compatibility. Half-open entries never retain unvalidated SYN payload bytes. This is mechanism wire integration only: endpoint option wiring, client cookie caching/deferred sending and pre-final-ACK application delivery remain separate work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 7413 requires valid-cookie SYN data acknowledgment, invalid-cookie fallback retransmission, and recommends SYN/SYN-ACK retransmissions without cookie options. It does not specify partial acceptance or local storage boundaries; prefix acknowledgment follows cumulative TCP sequence semantics, and retaining only validated bytes preserves the listener rule that half-open state is small.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 726, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
