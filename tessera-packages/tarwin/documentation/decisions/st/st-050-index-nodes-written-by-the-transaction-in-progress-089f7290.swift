import DocKit

/// DocKit conversion of `ST-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-050 — Index nodes written by the transaction in progress are rewritten in place; nodes…", path: "tarwin/decisions/st/st-050-index-nodes-written-by-the-transaction-in-progress-089f7290")
enum DecisionST050IndexNodesWrittenByTheTransaction089F7290 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Index nodes written by the transaction in progress are rewritten in place; nodes reachable from a committed anchor are never written. Every transaction starts allocating at the anchor's first unused sector, so sectors written by a transaction that failed before its anchor are written over by the next one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Each record of a multi-record transaction updates the tree; rewriting the path's own uncommitted nodes keeps a transaction's cost at the nodes it touches, not that times its records. Nothing committed can reference an uncommitted sector, so reusing it cannot damage a snapshot, and without it a failed transaction on a nearly full volume would consume the space the retry needs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1657, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
