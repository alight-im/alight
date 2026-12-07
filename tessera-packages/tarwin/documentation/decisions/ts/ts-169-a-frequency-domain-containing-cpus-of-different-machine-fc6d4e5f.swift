import DocKit

/// DocKit conversion of `TS-169` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-169 — A frequency domain containing CPUs of different machine-reference capacities measures…", path: "tarwin/decisions/ts/ts-169-a-frequency-domain-containing-cpus-of-different-machine-fc6d4e5f")
enum DecisionTS169AFrequencyDomainContainingCpusOfFC6D4E5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A frequency domain containing CPUs of different machine-reference capacities measures section 12.7 utilization as exact capacity-weighted execution time: each member's elapsed window is weighted by that CPU's machine capacity, not merely counted as one CPU. The exact numerator and denominator are accumulated as 192-bit fixed-point integers and divided without floating point or premature scaling. Performance-state coordination's `clusterHeads`/`nextCPU` output is therefore persistent caller-pinned membership storage after a successful build, not just scratch, and the energy package carries a separate capacity-weighted `ClusterFrequencyGovernor` beside tarwin-sched's unweighted governor embedded in `ClusterFrequencyControl`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 says cluster frequency follows decayed utilization but does not define the aggregate on a heterogeneous cluster. Counting a little CPU and a big CPU alike would raise frequency for half the machine's capacity class when only a small core is busy, defeating the section 12 energy model. Machine-capacity weighting is the same unit in which coordinated points express capacity demand. Persistent chain storage lets one frequency pass cost only its own cluster's members instead of scanning unrelated CPUs; the exact wide arithmetic makes heterogeneous ratios truthful at every machine size representable by the chain and across the full capacity range. Tests: `EnergyCoordinatorTests` heterogeneous utilization/frequency behavior; benchmark: `EnergyScaleBenchmarkTests.testCapacityWeightedUtilizationCostIsIndependentOfMachineSize`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3053, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
