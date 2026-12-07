import DocKit

/// DocKit conversion of `AH-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-031 — CPU frequency on the hosted machine (OperatingPoints.swift) is what the hardware does…", path: "tarwin/decisions/ah/ah-031-cpu-frequency-on-the-hosted-machine-operatingpoints-swift-6507147a")
enum DecisionAH031CpuFrequencyOnTheHostedMachine6507147A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        CPU frequency on the hosted machine (`OperatingPoints.swift`) is what the hardware does with a request, not the choice of one. `installClusters` describes the clusters once: disjoint CPU ranges, each with up to 64 operating points strictly ascending in frequency and not descending in capacity, a transition latency in counter ticks and the point firmware left it at; a CPU in no cluster has no frequency. A point carries the fields of tarwin-sched's `FrequencyPoint` and tarwin-power's `CPUEnergyPoint` (`hz`, `capacity`, `powerMicrowatts`); the machine acts on `hz` alone. `requestFrequency(cluster:hz:)` accepts only a frequency that is exactly one of the cluster's points, from any thread; the cluster keeps its present point for the transition latency, a later request replaces one under way with its own latency, and repeating the pending request does not restart it. `imposeFrequencyLimit` is the hardware's own ceiling (thermal or power delivery), called by the test as the hardware: it acts at once, clamps the delivered point to the highest one at or below the limit (the lowest point when none is), leaves the request standing, and raises the optional wired limit line when it changes the delivered frequency. The machine counts, per cluster and point, the counter ticks run at the delivered point (`operatingPointResidency`) and the delivered changes; both are settled lazily at each call, so no CPU or timer is involved in a transition. Frequency does not scale the counter or `execute`, and the machine keeps no energy meter. A reset machine refuses requests.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7 item 1 and 26.4 put the choice and the thermal cap in the scheduler and the power policy, and section 26.5 computes energy from run time per frequency; what they need from an architecture is a request that completes later, the frequency really delivered when hardware limits it, and something to check the kernel's per-frequency book against. Exact-point requests follow tarwin-power's rule that a frequency absent from the certified model is unmodelled. An energy meter would have to model idle and per-CPU load, which is the kernel's estimate to make, not the port's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2039, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
