import DocKit

/// DocKit conversion of `TS-188` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-188 — The hosted machine's per-CPU deadline comparator is bound to the deep timer lane's…", path: "tarwin/decisions/ts/ts-188-the-hosted-machine-s-per-cpu-deadline-comparator-8114408a")
enum DecisionTS188TheHostedMachineSPerCpu8114408A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine's per-CPU deadline comparator is bound to the deep timer lane's architectural hardware as `HostedDeadlineTimerHardware`: arming replaces the previous program exactly as the one-shot generic timer, TSC-deadline and Sstc comparators do, and disarming withdraws an already pending timer interrupt, which is the idempotent cancellation the lane's interrupt and idle entry paths assume. The counter read is the calling CPU's own read, valid as the lane's comparator epoch because clock publication is only ever composed over machines whose CPUs were proven to share one counter epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 17.2 rule 3 requires deadline timers on per-CPU architectural comparators. The deep lane machinery is hardware-independent, so the binding belongs in the hosted composition layer rather than in the freestanding package; keeping it out of the lane also keeps the lane testable with model hardware. Hosted validation then exercises the machine forms the unit tests cannot: a boot timer programmed through a lane is delivered by the machine's interrupt hardware exactly when the counter crosses the closing window and never before, and a two-CPU UTC step is machine-complete only after the remote CPU's lane recomputes its wall-clock projections and reprograms its own comparator, with both CPUs delivering at the corrected instant. Tests: `HostedDeepTimerMachineTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 103, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
