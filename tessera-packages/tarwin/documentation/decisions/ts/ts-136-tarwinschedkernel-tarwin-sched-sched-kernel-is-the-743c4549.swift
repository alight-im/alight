import DocKit

/// DocKit conversion of `TS-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-136 — TarwinSchedKernel (tarwin-sched/sched-kernel) is the scheduler as a kernel runs it…", path: "tarwin/decisions/ts/ts-136-tarwinschedkernel-tarwin-sched-sched-kernel-is-the-743c4549")
enum DecisionTS136TarwinschedkernelTarwinSchedSchedKernelIs743C4549 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinSchedKernel` (`tarwin-sched/sched-kernel`) is the scheduler as a kernel runs it: `KernelScheduler<Platform>` lays out, in memory the kernel gives it, one run queue, one timer queue and one record per processor, the placement board, the SMP coordinator and the cluster deadline ledger (a cluster's capacity is its processors'), and serializes them with one lock, kcore's `RawSpinLock`, taken with interrupts masked and held across the register switch so the thread that resumes releases it. Three rules make that correct while a processor has not yet taken a reschedule interrupt: a thread entering the scheduler first lets its processor catch up with its run queue; a thread whose registers are still on a processor is not moved to another (the move is refused and retried); every change to another processor's run queue is followed by a reschedule interrupt to it. Each processor's timer is programmed, at the end of every scheduler operation on it, for the earlier of its run queue's next event and its timers' next wake, and turned off when neither needs it. The boundary below it is `KernelSchedulerPlatform` (counter, interrupt mask, current processor, one-shot timer, register switch, reschedule interrupt, idle wait, a thread's scheduler record and placement facts, the timer objects' wake and firing, the fault). A broken invariant is a named kernel fault, never a silent continuation. The folder is not `kernel` because SwiftPM identifies a local package by its folder name (GP-049).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7, 12.8 and 17.2 state per-processor queues, wake placement, idle pull, balancing and tickless timers, but not how the pieces are serialized or how a processor learns of a change made elsewhere. The composition existed only as the scenario of the SMP scheduling probes (`tarwin-sched/tests/SMPSchedulingProbe/Scenario.swift`), which no kernel can link; this is the same design as a module, so adopting it is a linking exercise. One lock is the simplest arrangement that is correct with a coordinator that reads and writes several run queues in one decision; every window it is held is measured against section 12.9's bound through `PreemptionBudgetMonitor` and reported to the platform's trace hook. `sched-kernel/tests` runs it with host threads as processors and threads (parallel processors, real lock contention); the benchmarks hold wake and block, sleep and early wake, create and remove and the interrupt work beside 65,536 threads; `check-embedded.sh` instantiates every operation freestanding without allocation for the three targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2473, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
