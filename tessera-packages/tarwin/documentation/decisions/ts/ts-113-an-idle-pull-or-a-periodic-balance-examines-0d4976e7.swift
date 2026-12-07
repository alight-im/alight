import DocKit

/// DocKit conversion of `TS-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-113 — An idle pull or a periodic balance examines a bounded number of ready threads of each…", path: "tarwin/decisions/ts/ts-113-an-idle-pull-or-a-periodic-balance-examines-0d4976e7")
enum DecisionTS113AnIdlePullOrAPeriodic0D4976E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An idle pull or a periodic balance examines a bounded number of ready threads of each scheduling class on a donor, the ones the donor's dispatcher would run first, and passes over the rest of that class (`forEachReadyMigrationCandidate(perClassLimit:)`, `SchedulerSMPCoordinator.migrationVisitLimit`). A class whose examined threads cannot move does not hide a lower class that can.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 says an idle CPU pulls work from the busiest CPU and does not say how many of that CPU's threads are considered. A donor may hold thousands of ready threads that the puller may not run (affinity, required features, Background work kept off performance cores by section 12.6); visiting them all made the cost of going idle grow with another CPU's queue. Threads of one class rotate through the head of their order as they are served, so a movable thread behind immovable ones is reached by a later pull or balance period.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1623, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
