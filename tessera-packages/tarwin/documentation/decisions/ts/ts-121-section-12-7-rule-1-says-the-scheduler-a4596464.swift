import DocKit

/// DocKit conversion of `TS-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-121 — Section 12.7 rule 1 says the scheduler chooses a cluster's frequency and section 26.4…", path: "tarwin/decisions/ts/ts-121-section-12-7-rule-1-says-the-scheduler-a4596464")
enum DecisionTS121Section127Rule1SaysA4596464 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 12.7 rule 1 says the scheduler chooses a cluster's frequency and section 26.4 rule 1 that thermal policy caps it, but neither says how the choice reaches hardware. `SchedulerFrequencyHardware` (`tarwin-sched/Sources/TarwinSched/FrequencyControl.swift`) is that boundary: one call asking a cluster for exactly one of its operating points, answered with the Monotonic time the point takes effect or with a refusal. `ClusterFrequencyControl` holds a cluster's governor and what its hardware last accepted, and `SchedulerSMPCoordinator.runClusterFrequencyPass` is one pass: measure, boost, select, ask. The hardware is asked only when the wanted point differs from the one it last accepted; a refusal records nothing but its count, so the next pass asks again. When the governor takes no selection in a pass, the ceiling is still acted on: a point already asked for stays if it is at or under the ceiling, otherwise the cluster is asked for the fastest usable point under it, and when no point is, for its slowest, reported as `ceilingUnmet`. There is no rate limit beyond the governor's decayed utilization. On the hosted machine `tarwin-sched/hosted` (`TarwinSchedHosted`) conforms `HostedSchedulerMachine` to `SchedulerMachine`, makes the hosted clusters the frequency hardware (`HostedFrequencyHardware`), and builds the governor's point table and the idle governor's state table from the machine's, index for index; an idle state's power is passed by the caller.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A request to frequency hardware costs a register write or a firmware call and a transition, so repeating an unchanged one is waste; recording a refused request would leave the scheduler believing in a frequency the cluster never took. A thermal cap that lapsed whenever a measurement failed would not be a cap, and a cluster with no point under the cap must say so, because section 26.4 rule 1 then restricts work instead. The hosted port deliberately does not import the scheduler, so the conformance and the tables belong beside the protocol's owner; the hosted idle description has no power figure because firmware's power description is a separate table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2449, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
