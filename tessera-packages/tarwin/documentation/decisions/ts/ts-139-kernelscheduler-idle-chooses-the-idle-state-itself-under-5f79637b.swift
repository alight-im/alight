import DocKit

/// DocKit conversion of `TS-139` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-139 — KernelScheduler.idle() chooses the idle state itself: under the scheduler lock, after…", path: "tarwin/decisions/ts/ts-139-kernelscheduler-idle-chooses-the-idle-state-itself-under-5f79637b")
enum DecisionTS139KernelschedulerIdleChoosesTheIdleState5F79637B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelScheduler.idle()` chooses the idle state itself: under the scheduler lock, after `settle` programmed the processor's timer, it computes `idleGovernorPlan` from that programmed deadline (kept in `KernelSchedulerProcessor.programmedDeadline`), the classes of the threads resident on the run queue, and the platform's `idleStates(on:)` and `idleLatencyPolicy`, and waits through `Platform.waitForInterrupt(plan:)`. A platform with no described states (the default: an empty table) gets `plan.state == nil` and the plain `waitForInterrupt()`. The plan is not armed on the run queue (`prepareIdleGovernor`/`armIdleState`): that pending state is consumed by the next machine switch, and here the switch to the idle context has already happened.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 rule 2 makes the governor choose from predicted idle duration and the latency the QoS mix tolerates; both are known only inside the composition at the moment it waits (the timer it has just programmed covers the run queue, the sleep timers and the timer objects), so a platform asked to wait with no argument would have to recompute them without the lock. The latency numbers and the state table stay with the platform, which is where the firmware model (section 5) puts them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2476, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
