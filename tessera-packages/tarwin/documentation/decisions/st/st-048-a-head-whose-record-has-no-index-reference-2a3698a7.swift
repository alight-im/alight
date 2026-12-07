import DocKit

/// DocKit conversion of `ST-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-048 — A head whose record has no index reference is answered by walking its chain, and a…", path: "tarwin/decisions/st/st-048-a-head-whose-record-has-no-index-reference-2a3698a7")
enum DecisionST048AHeadWhoseRecordHasNo2A3698A7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A head whose record has no index reference is answered by walking its chain, and a writer continuing it writes no index: a chain volume is not converted. A blank volume starts indexed. `TrfsVolume.branch` to a root keeps that root's mode.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Building an index for an existing chain means replaying its whole history inside one transaction with fixed state; images written before the index must stay mountable and writable in the kernel's no-allocation profile, and every image the tools write from now on is indexed from its first transaction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1655, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
