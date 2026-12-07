import DocKit

/// DocKit conversion of `IP-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-031 — Asynchronous Channel.call transaction state is reserved before the request can be…", path: "tarwin/decisions/ip/ip-031-asynchronous-channel-call-transaction-state-is-reserved-4bb7e111")
enum DecisionIP031AsynchronousChannelCallTransactionStateIs4BB7E111 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Asynchronous Channel.call transaction state is reserved before the request can be observed, then paired with a completion operation whose attachment is a generation-checked fixed-slot token. Response matching, deadline expiry, operation cancellation and peer close each consume the transaction exactly once before provider-owned user-memory copying begins.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires many outstanding calls and exactly-once completion, but does not specify how transaction ownership is composed with completion-port cancellation. Reserving before visibility closes the direct-switch race in which a server can reply before the submit path returns; carrying only the caller process and response addresses in the table preserves the rule that the kernel never queues a copy of the response while keeping lookup and cancellation independent of unrelated outstanding calls.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1408, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
