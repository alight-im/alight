import DocKit

/// DocKit conversion of `TS-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-108 — A machine that runs threads under SchedulerHeart switches register state after the…", path: "tarwin/decisions/ts/ts-108-a-machine-that-runs-threads-under-schedulerheart-switches-24a60ff3")
enum DecisionTS108AMachineThatRunsThreadsUnder24A60FF3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A machine that runs threads under `SchedulerHeart` switches register state after the scheduler operation returns, not inside `SchedulerMachine.restore`: with interrupts masked it reads `heart.running`, programs the CPU's timer from `combinedWakeProgramming`, publishes the incoming thread's kernel stack top and switches contexts (`tarwin-sched/tests/Aarch64SchedulingProbe/Probe.swift`, `settle`). `save`, `restore` and `enterIdle` record which thread's state is live.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the save and restore boundary and not when the stack changes. A heart operation finishes its accounting and trace event after `restore` returns, using its own frame; switching stacks inside `restore` would leave the run queue mid-operation on a suspended stack while the next thread enters the scheduler. Deferring to the end of the operation keeps every operation whole and makes one place program the timer for whichever thread runs next.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1618, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
