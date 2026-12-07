import DocKit

/// DocKit conversion of `TS-138` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-138 — The multiprocessor scheduling probes (tarwin-sched/tests/SMPSchedulingProbe, built for…", path: "tarwin/decisions/ts/ts-138-the-multiprocessor-scheduling-probes-tarwin-sched-tests-93ca4ad3")
enum DecisionTS138TheMultiprocessorSchedulingProbesTarwinSched93CA4AD3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multiprocessor scheduling probes (`tarwin-sched/tests/SMPSchedulingProbe`, built for aarch64, rv64 and x64) run `KernelScheduler` itself: `Scenario.swift` is a `KernelSchedulerPlatform` (`ProbePlatform`) over each target's counter, timer, interrupt mask, register switch and reschedule interrupt, gives the scheduler its memory from the image's arena, and holds no lock, run queue, timer queue or placement code of its own. What the probe checks beyond the scheduler's own answers comes from outside it: the stack a thread-work interrupt arrived on, the machine events of each run queue (a thread switched to is the one the run queue says is on the processor; a thread woken by its timer and switched to at the same instant), and a word per thread kept from those events that must agree with the processor the thread's scheduler record names. The scenario also wakes a thread out of a sleep to a far deadline (`KernelSleepEnd.woken`) and creates, refuses and removes deadline reservations through `createDeadline` and `remove`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A probe that carries a copy of the composition proves the copy. With the module under the probe, the lock held across the register switch, the catch-up at scheduler entry, the refusal to move a thread whose registers are still on a processor and the per-processor timer programming of TS-136, and the sleeper's own timer cancellation of TS-137, are exercised with real interrupts on three instruction sets. The independent checks stay in the probe because a scheduler cannot vouch for itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2475, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
