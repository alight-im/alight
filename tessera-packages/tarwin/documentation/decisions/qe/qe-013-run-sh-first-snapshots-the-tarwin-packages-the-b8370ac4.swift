import DocKit

/// DocKit conversion of `QE-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-013 — run.sh first snapshots the Tarwin packages, the Tessera build compositions and their…", path: "tarwin/decisions/qe/qe-013-run-sh-first-snapshots-the-tarwin-packages-the-b8370ac4")
enum DecisionQE013RunShFirstSnapshotsTheTarwinB8370AC4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `run.sh` first snapshots the Tarwin packages, the Tessera build compositions and their path dependencies onto a local file system with `snapshot-tree.sh`, then executes the copy's own `run.sh`; the snapshot is updated in place between runs so object and tool builds remain reusable. A snapshot containing an unfetched all-zero Cairn placeholder stops without a verdict.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        An end-to-end run takes hours, while a Cairn workspace can be synced or its mount can be restarted underneath it; either failure would mix or invent boundaries. The copy is the one state of the tree the run reports on, and detecting a placeholder keeps a sparse-workspace artifact from being recorded as a compile failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2319, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
