import DocKit

/// DocKit conversion of `TS-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-117 — A job's cap on reserved deadline budget (section 12.3 rule 3) is kept by…", path: "tarwin/decisions/ts/ts-117-a-job-s-cap-on-reserved-deadline-budget-ee414ea2")
enum DecisionTS117AJobSCapOnReservedEE414EA2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A job's cap on reserved deadline budget (section 12.3 rule 3) is kept by `JobReservationLedger` (`tarwin-sched/Sources/TarwinSched/JobReservation.swift`): one row per job at the job tree's storage index, holding the cap and the total reserved by the job and every job below it. A reservation is admitted only when it fits under the cap of the job and of each ancestor, and is charged to all of them, so the cost is the job's depth and does not grow with the number of jobs or threads. Replacing a reservation gives the old one back first. Lowering a cap below what is reserved revokes nothing and admits nothing until the total is back under it. A job is retired only with nothing reserved and no child. `terms(for:replacing:)` gives the `jobUsedPpb`/`jobLimitPpb` pair the existing admission (`canAdmit`, `DeadlineClusterLedger`, `reclassifyDeadline`, `SchedulerThreadPlacement`) takes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 says a job's policy can cap the total its processes may reserve, and section 11.1 makes a job's limits apply to its subtree, but neither says where the total is kept or what a lowered cap does to reservations already admitted. The job tree keeps per-job state of other packages in parallel arrays at its index and counts processes and footprint by walking ancestors, so the ledger does the same. Revoking an admitted reservation would break a guarantee the kernel gave; refusing new ones is the smallest behavior that still enforces the cap.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1627, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
