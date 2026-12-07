import DocKit

/// DocKit conversion of `TS-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-040 — The job-freeze controller commits a user-return stop before notifying the scheduler…", path: "tarwin/decisions/ts/ts-040-the-job-freeze-controller-commits-a-user-return-330df61f")
enum DecisionTS040TheJobFreezeControllerCommitsA330DF61F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The job-freeze controller commits a user-return stop before notifying the scheduler veto, and on thaw releases the scheduler veto before clearing controller visibility. Failure to install or release the veto leaves the controller stopped so retry remains possible.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-031 requires the job-thaw composition alone to clear freeze visibility but does not define the cross-package transaction order. Commit-before-notify prevents user execution without a scheduler veto; release-before-clear prevents a thread from losing both the stop record and the veto while still frozen.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 866, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
