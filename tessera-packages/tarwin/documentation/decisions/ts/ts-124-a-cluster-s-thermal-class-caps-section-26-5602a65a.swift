import DocKit

/// DocKit conversion of `TS-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-124 — A cluster's thermal class caps (section 26.4 rule 1, section 12.1) are given to all of…", path: "tarwin/decisions/ts/ts-124-a-cluster-s-thermal-class-caps-section-26-5602a65a")
enum DecisionTS124AClusterSThermalClassCaps5602A65A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A cluster's thermal class caps (section 26.4 rule 1, section 12.1) are given to all of its run queues by `SchedulerSMPCoordinator.applyThermalThrottle(cluster:policy:now:reschedule:)` (`tarwin-sched/Sources/TarwinSched/ClusterThrottle.swift`). It installs the caps on each run queue of the cluster (`SchedulerHeart.stateThermalThrottlePolicy`) without switching anything, and names each CPU whose caps changed; that CPU chooses again in `dispatch` when it takes the reschedule interrupt. A queue whose time is ahead of the pass refuses and is counted, and the next pass asks it again. `ClusterThermalFrequency.pass` calls it when the caps differ from those every queue of the cluster was last given. Three rules of the run queue changed with it: caps equal to the installed ones keep the accounting window and its service; caps over the same window as the ones they replace are held against the service already counted in that window; `applyThermalThrottlePolicy` inside a kernel floating-point bracket installs the caps and defers the selection to the outermost leave.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The caps came out of the thermal pass and nothing gave them to a queue. A CPU's registers are switched only by that CPU (the hosted machine faults otherwise, and the multiprocessor probe's third rule is a reschedule interrupt after every change to another processor's queue), so the cluster step changes queue state only. Restarting the window on every statement gave a capped class a fresh allowance per pass, so a composer passing more often than the window enforced nothing, and a cluster going from Serious to Critical renewed the allowance it was tightening. Refusing inside a floating-point bracket lost the caps for a cluster step that cannot wait for the bracket; a wake-up in the same place is deferred, not refused. The cost is the cluster's CPUs: 5.1 µs for eight CPUs on a debug build, the same on 16 and 4,096 CPUs and with 2 or 60 threads a queue.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2461, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
