import DocKit

/// DocKit conversion of `PT-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PT-005 — An explicit process termination request records exactly the claimant presented to the…", path: "tarwin/decisions/pt/pt-005-an-explicit-process-termination-request-records-exactly-78492c7e")
enum DecisionPT005AnExplicitProcessTerminationRequestRecords78492C7E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An explicit process termination request records exactly the claimant presented to the process's once-only exit edge. A terminal job gate continues to prevent dispatch and still makes gate-driven last-thread completion `jobKilled`, but it never rewrites a concurrent exit, direct kill, crash or jetsam claim presented through `requestExit`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.5 gives termination causes no priority order beyond the first claimant. Deriving the recorded cause again from the job gate inside `requestExit` made an already-won exit, crash or jetsam race retroactively look like a job kill even when the job-kill claimant had not yet reached the process. Keeping the exact cause at the single explicit acceptance edge preserves observable death attribution while the gate remains authoritative for whether user code may run again. Tests: `ProcessTests.testTerminalJobDoesNotRewriteAnExplicitDeathClaim`, `testJobKillClaimIsExactWhenItWinsTheTerminationRace`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 238, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
