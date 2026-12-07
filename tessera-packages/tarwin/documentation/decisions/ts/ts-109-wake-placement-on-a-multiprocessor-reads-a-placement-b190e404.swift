import DocKit

/// DocKit conversion of `TS-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-109 — Wake placement on a multiprocessor reads a placement board instead of every run queue.", path: "tarwin/decisions/ts/ts-109-wake-placement-on-a-multiprocessor-reads-a-placement-b190e404")
enum DecisionTS109WakePlacementOnAMultiprocessorReadsB190E404 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake placement on a multiprocessor reads a placement board instead of every run queue. Each run queue publishes its runnable load and whether it runs a thread on one atomic word of its own cache line, and its place in a bitmap of unloaded CPUs, whenever a thread enters, leaves or is selected (`tarwin-sched/Sources/TarwinSched/PlacementBoard.swift`). The coordinator groups CPUs that section 12.6 and 12.8 cannot tell apart (features, capacity, energy cost, efficiency, isolated siblings) and orders the groups by the wake ranking. A wake names the CPU its thread rests on, then takes the first unloaded online CPU (lowest cluster, then lowest CPU) of the best group that admits one, examining a bounded number per group; when the best groups are all loaded it takes the least loaded of a bounded sample of each plus the resident CPU, the sample starting at a point derived from the thread and the time. Up to which of several equally ranked unloaded CPUs it takes, the choice equals the ranking of every CPU (`selectWakeCPU`) whenever each best group has an admissible unloaded CPU within the bound or is no larger than the sample; beyond that it is an admissible CPU of the best group, not always the least loaded one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 says balancing happens at wake-up by choosing the CPU and section 12.11 bounds wake-up latency, but neither says how the CPU is found. Ranking every CPU made one wake cost 0.9 µs on 8 CPUs and 2 ms on 4,096, forty times the 50 µs target, and required every queue to be held. A bounded sample keeps a wake at the same cost on any machine (`SMPWakePlacementTests.testWakeCostIsIndependentOfCPUCount`); idle pull and periodic balancing (section 12.8) correct what a sample misses. The atomics are the toolchain's `Synchronization` module, which compiles for the three freestanding targets without a runtime.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1619, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
