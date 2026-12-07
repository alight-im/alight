import DocKit

/// DocKit conversion of `TS-163` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-163 — DeepTimerLane (tarwin-time/deep) is the per-CPU composition boundary for native timer…", path: "tarwin/decisions/ts/ts-163-deeptimerlane-tarwin-time-deep-is-the-per-cpu-1195b214")
enum DecisionTS163DeeptimerlaneTarwinTimeDeepIsThe1195B214 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeepTimerLane` (`tarwin-time/deep`) is the per-CPU composition boundary for native timer queues: one Monotonic queue, one Boot queue, the deadline center those queues publish into, and the one-shot comparator state machine live in one serialized object. Every arm, rearm, cancellation, wake-mark change, drain or resume refresh republishes only the owning queue's earliest closing window. Draining alternates the two queues one expiry at a time rather than using the center root as a dispatcher key; the center also aggregates scheduler, timer-object and accounting sources whose owners must drain themselves, while exact deadlines on different clocks have no consumer-visible cross-clock ordering. CPU-accounting publication helpers require the accounting sample and consumer count from one serialized snapshot; an empty CPU-timer queue publishes nothing, while a nonempty queue with missing or mismatched evidence publishes unavailable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires coalesced timers on per-CPU architectural comparators but does not say how independently owned queues reach one comparator or how interrupt batching treats multiple clocks. Putting mutation and republication in one lane makes a timer impossible to arm without updating the comparator evidence, and bounded alternating drain prevents a backlog on one clock from starving the other without inventing an ordering between Monotonic and Boot instants. The accounting rule implements TS-056/TS-058 at the actual queue boundary: a missing sample is not the same as a stopped clock, so fail-closed uncertainty reaches idle policy instead of silently deleting the timer. Tests: `DeepTimerLaneTests`, `DeepCPUAccountingTests`; benchmarks: `testFullLaneRearmPublicationBenchmark` and `testFullLaneArmAndDrainBatchBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2993, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
