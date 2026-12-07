import DocKit

/// DocKit conversion of `TS-145` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-145 — KernelScheduler.withPropagation runs a body on the one WaitPropagation graph under the…", path: "tarwin/decisions/ts/ts-145-kernelscheduler-withpropagation-runs-a-body-on-the-one-93e5cb27")
enum DecisionTS145KernelschedulerWithpropagationRunsABodyOn93E5CB27 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelScheduler.withPropagation` runs a body on the one `WaitPropagation` graph under the scheduler lock, with a thread's own class read from the run queue that holds it and an apply that sets the inherited class there without selecting. The graph holds `waitEdges` waits (default: one per thread the scheduler may hold). A deadline thread counts as UserInteractive in the graph. A changed run queue selects at its reschedule interrupt; the caller's own at the end of its direct operation or at the thread work `KernelSchedulerPlatform.requestThreadWork` asks for (default: a reschedule interrupt to itself). `reclassify` and `reclassifyDeadline` update the thread's wait and rerun the cascade from it. `remove` ends the wait the removed thread was in (`WaitPropagation.end(waiter:)`) and reruns the cascade from the thread it waited on; waits other threads have on the removed thread stay until their owner names another thread or ends them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 rule 3 propagates the highest waiting class to the owner, transitively. Callers hold a channel or mutex spinlock, where a thread switch is impossible, so the class is recorded at once and the selection follows at the first point the processor can switch. The graph takes classes Background to UserInteractive only, and nothing a wait lends can raise a deadline thread, so standing as UserInteractive lets a cascade pass through it. A removed thread's own wait is one edge, found through the waiter index, so `remove` can end it in constant time and a dead thread never keeps a class lent; the waits on it may number as many as there are threads, and only their owner knows who does the work next.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2482, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
