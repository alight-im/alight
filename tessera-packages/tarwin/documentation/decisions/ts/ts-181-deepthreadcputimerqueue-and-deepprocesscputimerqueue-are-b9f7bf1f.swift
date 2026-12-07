import DocKit

/// DocKit conversion of `TS-181` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-181 — DeepThreadCPUTimerQueue and DeepProcessCPUTimerQueue are the deep owner boundaries for…", path: "tarwin/decisions/ts/ts-181-deepthreadcputimerqueue-and-deepprocesscputimerqueue-are-b9f7bf1f")
enum DecisionTS181DeepthreadcputimerqueueAndDeepprocesscputimerqueueAreB9F7BF1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeepThreadCPUTimerQueue` and `DeepProcessCPUTimerQueue` are the deep owner boundaries for ThreadCpu and ProcessCpu timers. Construction fixes the nonzero thread or process clock identity and wake-system incapability; arming and rearming consume only the matching accounting snapshot shape; mutation-and-replan validates a live Monotonic center registration before touching the queue; migration transfers exact deadline, window-end, phase, cookie and key evidence without wall-clock reinterpretation; and draining always republishes the current accounting projection even when no timer is due. A ProcessCpu zero-consumer sample still drains a checkpoint already crossed in consumed CPU time, while missing evidence publishes uncertainty rather than withdrawing a live timer. Interrupt-safe forms mask across mutation or drain, conversion, center publication and comparator programming.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-053, TS-056, TS-058 and TS-074 define the execution-time clock semantics, but the package previously exposed only loose helpers over an unowned `OneShotTimers` value. A caller could apply a thread sample to a process queue, mutate without the registration validation, migrate by cancel-and-rearm, or leave the comparator programmed for a projection made stale by preemption. The owner types make wrong-clock composition unrepresentable at the package boundary while keeping delivery authoritative in consumed CPU time and using Monotonic only as the architectural retest. Republication after an empty drain is necessary because preemption makes the same CPU-time checkpoint correspond to a later real-time instant. Tests: `DeepCPUTimerQueueTests`; benchmarks: `testFullThreadCPUQueueAccountingReplanBenchmark` and `testThreadCPUQueueRoundTripMigrationBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 176, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
