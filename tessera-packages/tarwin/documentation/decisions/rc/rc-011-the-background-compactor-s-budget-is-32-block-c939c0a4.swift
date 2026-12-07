import DocKit

/// DocKit conversion of `RC-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-011 — The background compactor's budget is 32 block operations per idle pass, constant rather…", path: "tarwin/decisions/rc/rc-011-the-background-compactor-s-budget-is-32-block-c939c0a4")
enum DecisionRC011TheBackgroundCompactorSBudgetIsC939C0A4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The background compactor's budget is 32 block operations per idle pass, constant rather than scaled (`compactorPassBudget`). Recompression of long-unused pages is planned before compaction of segments, and compaction only when the victim's utilization is at or below half.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A 16 KiB page at zstd level 1 costs microseconds, so 32 operations is a few hundred microseconds of idle-time work: enough to drain fragmentation steadily, small enough that a fault burst never waits behind a meaningful queue. Recompression shrinks blocks in place and needs no free space, so it strictly precedes moves; above half utilization moving blocks repays less memory than the copies cost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2949, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
