import DocKit

/// DocKit conversion of `EX-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-070 — An endpoint listener resolves MP_JOIN tokens against live sessions at SYN arrival…", path: "tarwin/decisions/ex/ex-070-an-endpoint-listener-resolves-mp-join-tokens-against-7941d1c9")
enum DecisionEX070AnEndpointListenerResolvesMpJoin7941D1C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An endpoint listener resolves MP_JOIN tokens against live sessions at SYN arrival, rejecting unknown or ambiguous tokens. A validated join attaches internally without completing a second endpoint accept. If its session disappears before the final ACK, the joined connection retains an MPTCP-specific reset until publication succeeds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.2 binds joins to existing connections and requires reset for an unknown token; token collisions cannot safely select an arbitrary session. A join is a subflow of the existing stream, not a new application connection.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 762, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
