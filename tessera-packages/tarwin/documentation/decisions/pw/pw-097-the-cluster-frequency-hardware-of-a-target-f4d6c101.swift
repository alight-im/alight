import DocKit

/// DocKit conversion of `PW-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-097 — The cluster frequency hardware of a target (SchedulerFrequencyHardware) is…", path: "tarwin/decisions/pw/pw-097-the-cluster-frequency-hardware-of-a-target-f4d6c101")
enum DecisionPW097TheClusterFrequencyHardwareOfAF4D6C101 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The cluster frequency hardware of a target (`SchedulerFrequencyHardware`) is `ClusterFrequencyActuator` over a `PerformanceRequestPort` that writes the calling CPU's request. A request is published in one atomic word per cluster and written at once when the calling CPU belongs to the cluster; every other CPU that must write it does so itself in `applyPending`, which it calls at the start of each scheduler pass, on leaving idle and when prompted. An idle CPU is not prompted. In a cluster any CPU can change, one CPU at a time writes the shared request: a pass that finds another CPU writing leaves it to that CPU, which looks again when done, and a request made on a CPU of the cluster waits out that one write. The effective time the scheduler gets is the point's transition time, plus the composition's `remoteDelayNanoseconds` when another CPU has to write. A refusal on the calling CPU is the scheduler's refusal and publishes nothing; a refusal on another CPU is counted, reported by `status(cluster:)` as `refusedCurrent`, and not repeated until the cluster is asked again or the CPU is invalidated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7 rule 1 and 26.4 rule 1 need the request to reach hardware, and a performance register is the CPU's own: a model specific register and an SBI register can only be written on that CPU. The scheduler calls under its composition lock and must not sleep, so it cannot wait for other CPUs; publishing a word and letting each CPU apply it costs the caller one store and the CPU two loads per pass, the same on 16 and 4,096 CPUs. Without one writer at a time two CPUs of a shared domain could write an older request after a newer one and record the newer as applied, leaving the cluster above a thermal ceiling with nothing pending. Waking an idle CPU to lower its frequency would spend energy to save none; it writes before it next runs a thread, which is before the frequency matters. Reporting a later CPU's refusal instead of retrying each pass keeps a failing firmware call off the hot path and lets the thermal policy see a ceiling that is not in force and move to the next step of the order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1881, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
