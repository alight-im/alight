import DocKit

/// DocKit conversion of `PT-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PT-003 — Process cleanup publishes the process object's TERMINATED signal inside the same…", path: "tarwin/decisions/pt/pt-003-process-cleanup-publishes-the-process-object-s-terminated-4df93adf")
enum DecisionPT003ProcessCleanupPublishesTheProcessObject4DF93ADF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process cleanup publishes the process object's TERMINATED signal inside the same validated job-tree detach operation that then moves population and footprint accounting. The publication edge runs after member validation and before accounting mutation, while job-death publication still runs after accounting; an invalid member refuses cleanup before either effect.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.5 orders termination evidence before job accounting. Detaching first let a killed job become observably Dead while its final process still did not signal TERMINATED, so a job waiter could win the race against the process's own observers. Separating validation and mutation into two calls would create a failure edge after the signal; one tree operation preserves exact ordering with no partially published cleanup. Test: `ProcessTests.testFinishCleanupPublishesProcessBeforeJobAccounting`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 251, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
