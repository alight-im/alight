import DocKit

/// DocKit conversion of `IP-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-037 — An asynchronous response that matches a transaction whose deadline already expired is…", path: "tarwin/decisions/ip/ip-037-an-asynchronous-response-that-matches-a-transaction-whose-a994b0cf")
enum DecisionIP037AnAsynchronousResponseThatMatchesAA994B0CF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An asynchronous response that matches a transaction whose deadline already expired is consumed and discarded with that transaction after the Timeout completion wins; it is not re-enqueued as ordinary channel input. Bytes are ordinary input only when they never matched the transaction or arrive after that transaction has already been consumed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 16.5 says a caller deadline cancels its call and that the server's reply to a cancelled call is discarded. The more general LibTessera rule that unmatched replies remain readable applies only after the message no longer identifies the cancelled live transaction; treating the matching expired response as ordinary input would resurrect exactly the reply the kernel was required to discard.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1414, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
