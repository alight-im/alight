import DocKit

/// DocKit conversion of `TS-141` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-141 — interruptThreadWork wakes at most KernelSchedulerPolicy.timerBatch due sleepers in one…", path: "tarwin/decisions/ts/ts-141-interruptthreadwork-wakes-at-most-kernelschedulerpolicy-46c572c2")
enum DecisionTS141InterruptthreadworkWakesAtMostKernelschedulerpolicy46C572C2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `interruptThreadWork` wakes at most `KernelSchedulerPolicy.timerBatch` due sleepers in one preemption-disabled window. Sleepers still due stay in the timer queue, so `settle` programs the processor's timer for the present, and the processor takes it again as soon as the window has closed and interrupts are enabled, in a new window; `fireTimerObjects` is documented to do the same with timer objects. `compose` takes the policy (period and batch, both above zero) and refuses others.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.9 bounds a preemption-disabled window at 20 µs, and a window that wakes every due sleeper grows with their number (65,536 sleepers of one process may share a deadline). Between two batches the pending reschedule and device interrupts are taken and a woken higher-class thread is dispatched, at the cost of one more timer entry per batch. The window still opens before the lock is taken, since waiting for a spinlock is time with preemption disabled and section 12.9 counts it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2478, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
