import DocKit

/// DocKit conversion of `IP-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-020 — ServiceTransactionTable embeds transaction and exact port/key cancellation hash chains…", path: "tarwin/decisions/ip/ip-020-servicetransactiontable-embeds-transaction-and-exact-port-10ba5929")
enum DecisionIP020ServicetransactiontableEmbedsTransactionAndExactPort10BA5929 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ServiceTransactionTable` embeds transaction and exact port/key cancellation hash chains, a free list, and a binary deadline heap in its fixed slots. Response matching consumes the transaction chain entry before user-memory or completion work; cancellation chain order is unspecified because exactly-once completion ownership, not drain order, is the observable contract. The heap positions occupy the same fixed slot storage as array metadata, so deadline queries and expiry do not scan unrelated calls.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-005 fixes the bounded matcher but not its lookup representation. Many Channel.calls may be outstanding on one endpoint, so hot open/match and timer-wheel queries cannot scan unrelated calls; embedded indexes keep the kernel allocation-free while preserving exact transaction attribution.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1397, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
