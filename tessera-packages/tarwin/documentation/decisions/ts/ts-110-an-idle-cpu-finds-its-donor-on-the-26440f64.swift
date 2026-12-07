import DocKit

/// DocKit conversion of `TS-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-110 — An idle CPU finds its donor on the placement board.", path: "tarwin/decisions/ts/ts-110-an-idle-cpu-finds-its-donor-on-the-26440f64")
enum DecisionTS110AnIdleCpuFindsItsDonor26440F64 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An idle CPU finds its donor on the placement board. The board also indexes the CPUs with waiting work: a runnable thread that is not the executing one. Slots are ordered by placement group, then cluster, then CPU, so one cluster's CPUs of one kind are a slot range found by binary search. The pull compares the waiting CPUs of the idle CPU's cluster and takes from the one with the greatest runnable load, the lower CPU on a tie, trying the next when the idle CPU can import none of its threads; then it does the same over the rest of the system. When more CPUs have waiting work than a bounded sample, the busiest of a sample is taken, the sample starting at a point derived from the idle CPU and the time. A CPU whose only runnable thread is executing is not a donor: an idle pull that finds none reports `noBalancingCandidate`. `pullIntoIdleCPU` takes no scratch buffer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 says an idle CPU pulls from the busiest CPU of its cluster, then of the system, and does not say how the busiest is found. Reading every queue made each idle transition cost in proportion to the machine, and on a machine where every CPU runs one thread it tried every CPU as a donor before giving up. A running thread cannot be pulled, so ranking only CPUs with waiting work loses no migration. The pull is exact whenever a cluster, and the rest of the system, each have no more waiting CPUs than the sample (`SMPIdlePullTests.testPullTakesFromTheDonorAnExhaustiveSearchPicks`); beyond that every pull still relieves one of the busiest sampled CPUs and periodic balancing evens the rest. `SMPIdlePullTests.testPullCostIsIndependentOfCPUCount` holds the cost equal at 16 and 4,096 CPUs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1620, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
