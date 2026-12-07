import DocKit

/// DocKit conversion of `TA-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-020 — Lifecycle terminal-standing job-kill attribution runs inside one object-space read…", path: "tarwin/decisions/ta/ta-020-lifecycle-terminal-standing-job-kill-attribution-runs-5677d4a4")
enum DecisionTA020LifecycleTerminalStandingJobKillAttribution5677D4A4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle terminal-standing job-kill attribution runs inside one object-space read epoch, exactly the reuse barrier TA-019 gave the jetsam claimant. The lifecycle gate proves the exact token generation live and the epoch then keeps the fixed process slot from being recycled beneath the task-space termination attempt if the process exits and finishes cleanup concurrently.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TA-019 closed the recycling race only for out-of-memory claimants. The job-kill edge still released the lifecycle gate after its generation proof and then used the bare process pointer without the epoch, so a concurrent exit could finish cleanup, release the kernel reference and recycle the pinned slot before `terminate` ran, letting a terminal job kill a later occupant of the slot and attributing that death as `jobKilled`. A wrong-process kill is not the harmless level-state reread the standing application tolerates, so the attribution edge needs the same object-lifetime barrier; if the process exits first, `terminate` loses the first-claimant race on the still-unrecycled slot rather than killing a recycled generation. Test: `LifecycleAdmissionTests.testJobKillTerminationRunsInsideTheObjectReadEpoch`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 89, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
