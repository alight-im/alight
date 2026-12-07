import DocKit

/// DocKit conversion of `IP-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-025 — ServiceTransactionTable also links every live asynchronous call into one intrusive…", path: "tarwin/decisions/ip/ip-025-servicetransactiontable-also-links-every-live-asynchronous-bf5d9d74")
enum DecisionIP025ServicetransactiontableAlsoLinksEveryLiveAsynchronousBF5D9D74 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ServiceTransactionTable` also links every live asynchronous call into one intrusive active chain embedded in the fixed slots. Peer close takes the chain head, so each victim is O(1) even late in the drain; the total close remains exactly the unavoidable O(live calls) needed to produce every owed completion. Chain order is unspecified because peer-close completion order is not observable as a transaction-ordering guarantee.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-020 fixed indexed lookup but left peer-close draining as repeated slab scans. That made each later victim cost more as lower slots became empty, violating the repository cost-shape rule even within the bounded table; the active chain adds two fixed words per slot and no allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1402, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
