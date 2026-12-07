import DocKit

/// DocKit conversion of `TS-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-112 — Periodic balancing inside a cluster reads the placement board, as wake and idle pull do.", path: "tarwin/decisions/ts/ts-112-periodic-balancing-inside-a-cluster-reads-the-placement-d2c94447")
enum DecisionTS112PeriodicBalancingInsideAClusterReadsD2C94447 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Periodic balancing inside a cluster reads the placement board, as wake and idle pull do. The coordinator keeps, for each cluster, the slot ranges of its CPUs of each placement group. The donor is the CPU of the cluster with waiting work and the greatest runnable load, the lower CPU on a tie; when more CPUs of the cluster have waiting work than a bounded sample, the busiest of a sample is taken, the sample starting at a point derived from the cluster and the time. The destination of a thread is chosen as a wake chooses its CPU (TS-109), among the cluster's other CPUs: the first unloaded CPU of the best-ranked group that may take the thread, else the least loaded of a bounded sample of that group; it is used only when it carries less load than the donor. When no ready thread of the busiest donor has such a destination, the next busiest is tried. A CPU whose only runnable thread is executing is not a donor, so a cluster with nothing waiting answers `noBalancingCandidate`. A destination that cannot import the thread or hold its reservation is passed over for the next-ranked one instead of ending the balance. `balanceCluster` takes no scratch buffers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 says balancing happens "periodically within clusters" and does not say how the two CPUs are found. Reading every run queue of the cluster once for the donor and once more per candidate thread made a balance cost in proportion to the cluster, on every period of every cluster. The choice equals a search of the whole cluster whenever the cluster has no more waiting CPUs than the sample and each of its groups either has an admissible unloaded CPU within the probe bound or is no larger than the sample (`SMPPeriodicBalanceTests.testBalanceMovesWhatASearchOfTheWholeClusterMoves`); beyond that each balance still relieves one of the busiest sampled CPUs toward a lighter one. `SMPPeriodicBalanceTests.testBalanceCostIsIndependentOfClusterSize` holds the cost equal in a 16-CPU and a 4,096-CPU cluster.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1622, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
