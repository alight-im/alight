import DocKit

/// DocKit conversion of `TS-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-100 — The scheduler's hook site for §27.3 scheduler events and §28.2 trace events is…", path: "tarwin/decisions/ts/ts-100-the-scheduler-s-hook-site-for-27-3-cae1953f")
enum DecisionTS100TheSchedulerSHookSiteForCAE1953F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The scheduler's hook site for §27.3 scheduler events and §28.2 trace events is `SchedulerMachine.schedulerEvent(_:)`, called with a `SchedulerEvent` (`contextSwitch`, `wakeUp`, `migration`) on the owning CPU at the instant the run queue commits the change, stamped with the scheduler's own Monotonic time and stable CPU identities. A wake-up is reported before any switch it causes; a migration is reported once, on the destination, only when committed (a rolled-back transfer reports nothing); a switch names the charged scheduling context so donated service is attributable. The default implementation observes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §27.3 lists switches, wake-ups and migrations as probe hooks and §28.2 puts context switches and wake-ups in the per-CPU trace rings, but neither says where the scheduler hands them over. `tarwin-sched` depends only on `tarwin-time`, so the boundary is the machine composition it already owns: the kernel composes ring writes and attached probes behind one statically dispatched call, an unobserved event costs nothing, and no scheduler state is exposed for an observer to mutate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1611, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
