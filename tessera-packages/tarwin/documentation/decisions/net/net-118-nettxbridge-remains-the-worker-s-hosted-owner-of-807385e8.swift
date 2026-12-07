import DocKit

/// DocKit conversion of `NET-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-118 — NetTxBridge remains the worker's hosted owner of storage, endpoint attribution and…", path: "tarwin/decisions/net/net-118-nettxbridge-remains-the-worker-s-hosted-owner-of-807385e8")
enum DecisionNET118NettxbridgeRemainsTheWorkerSHosted807385E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `NetTxBridge` remains the worker's hosted owner of storage, endpoint attribution and release-callback adaptation, while publication, pool backpressure, paced fair-queue dispatch, recovery and pin completion are the converted `TxBridge`. Scatter vectors are lent through an explicit owner scope in that form, and the hosted array surface adapts to it without changing worker-visible backpressure or completion behavior.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Keeping parallel hosted queue machinery beside the converted bridge duplicated ownership and left scatter lifetimes expressible only as returned pointers. One converted bridge makes packet publication and recovery exact, while the explicit owner scope keeps borrowed vector memory valid for precisely the publication that uses it. Tests: `TxBridge` and `NetTxBridge` suites.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 121, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
