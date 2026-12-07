import DocKit

/// DocKit conversion of `EX-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-058 — An MPTCP-aware listener rejects unknown or malformed MP_JOIN tokens, invalid or missing…", path: "tarwin/decisions/ex/ex-058-an-mptcp-aware-listener-rejects-unknown-or-malformed-58627533")
enum DecisionEX058AnMptcpAwareListenerRejectsUnknown58627533 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An MPTCP-aware listener rejects unknown or malformed MP_JOIN tokens, invalid or missing third-ACK proofs, and third-ACK data or FIN with a TCP RST carrying MP_TCPRST reason 1. When joining is disabled on an MPTCP-capable listener, the reset uses administratively prohibited reason 3. A refused reset occupies the bounded listener backlog until publication succeeds or the half-open lifetime expires; when the backlog is already full an unqueued SYN must be retried by its sender. MP_JOIN cannot use Fast Open to bypass proof validation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.2 requires RST for unknown tokens and failed or missing proofs, allows an administrative reason for policy rejection, and prohibits data in PRE_ESTABLISHED. Retaining a rejected half-open's reset preserves the required signal under egress backpressure without admitting a connection.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 750, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
