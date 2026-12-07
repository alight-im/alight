import DocKit

/// DocKit conversion of `TS-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-116 — The multiprocessor on-target scheduling probe…", path: "tarwin/decisions/ts/ts-116-the-multiprocessor-on-target-scheduling-probe-tarwin-sched-1c0c732f")
enum DecisionTS116TheMultiprocessorOnTargetSchedulingProbe1C0C732F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multiprocessor on-target scheduling probe (`tarwin-sched/tests/SMPSchedulingProbe/Scenario.swift`, with `Aarch64SMPSchedulingProbe` as its first architecture boundary) composes `SchedulerSMPCoordinator` the way its contract asks: one scheduler composition lock, taken with interrupts masked and held across the register switch, so the thread that resumes releases it and a thread's registers are saved before another processor can restore them. A processor learns of a change another one made to its run queue from the reschedule interrupt; until then it may still be on a thread its run queue no longer has running, so a thread entering the scheduler first lets its processor catch up, `migrateMachineFrame` refuses to move a thread whose registers are still on a processor (an idle pull refused for that is retried), and every change to another processor's run queue is followed by a reschedule interrupt, which also reprograms that processor's timer. Each processor has its own timer queue; the thread's owner records its resident processor from the migration event. Threads that never yield issue the architecture's spin hint, and the probe starts the other processors with a bare PSCI CPU_ON instead of the kernel's PSCI client.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 gives the three balancing points and section 12.9 says preemption is off only under spinlocks, but neither says how a run-queue change made on one processor reaches the processor it concerns. Holding the lock across the switch is the smallest rule that makes "saved before restored" hold without a per-thread on-processor flag; the three rules are what the coordinator's "caller holds the composition lock" contract leaves to the composition. The spin hint is what makes QEMU's single-threaded instruction-counted mode interleave the processors finely instead of in 100 ms turns, so shares and latencies mean something; the figures remain emulator time. The kernel's PSCI client requires PSCI 1.1, and the probe has to run on emulators that offer 0.2, where CPU_ON is the same call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1626, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
