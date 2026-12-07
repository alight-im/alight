import DocKit

/// DocKit conversion of `TS-140` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-140 — A cluster's periodic work in TarwinSchedKernel is one pass (Clusters.swift): one round…", path: "tarwin/decisions/ts/ts-140-a-cluster-s-periodic-work-in-tarwinschedkernel-is-d2440c51")
enum DecisionTS140AClusterSPeriodicWorkInD2440C51 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A cluster's periodic work in `TarwinSchedKernel` is one pass (`Clusters.swift`): one round of `balanceCluster` (section 12.8) and one `runClusterFrequencyPass` (section 12.7 rule 1), at most once in `KernelSchedulerPolicy.clusterPeriodNS`. A pass is armed only while it has work: a processor of the cluster has a thread waiting behind the one it runs, or the cluster's frequency inputs changed (a processor of it switched threads, or the platform called `reviewFrequency(clusterOf:)` for new operating points, a moved thermal ceiling or changed work-interval demand) and the last pass had not found the frequency at rest. The frequency is at rest when the hardware holds the selected point and that point is also the one selected for the utilization the decayed average is heading to. An armed pass is carried by the timer of one processor of the cluster that runs a thread (the carrier), never by an idle processor's; a carrier that goes idle hands it to another running processor with a reschedule interrupt, or leaves it for the first processor of the cluster that runs a thread. Any processor of the cluster whose thread-work interrupt finds the pass due runs it. A cluster is governed only after the platform has said it has operating points (`reviewFrequency`), and `frequencyDomain(cluster:)`, `thermalCeilingHz`, `workIntervalDemandPpb` and `requestFrequency` are platform hooks called under the scheduler lock.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7 rule 2 and 17.2 rule 3 forbid a periodic tick on idle processors and on processors running a single thread, so the period cannot be a free-running timer: it exists only while there is imbalance to remove or a frequency still moving, and a processor running one thread in a cluster where nothing changes takes no interrupt for it. Carrying the pass on one processor's timer keeps the cost of a period at one interrupt per cluster rather than one per processor. The frequency driver, the thermal policy and the work-interval registry live outside the scheduler (sections 5, 26.4, 12.4), hence hooks; they change rarely and know when they do, hence the explicit `reviewFrequency` instead of polling them every period.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2477, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
