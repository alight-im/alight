import DocKit

/// DocKit conversion of `DV-147` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-147 — Replacement-backoff timers are shell-owned exact tokens in DriverRestartTimerQueue: at…", path: "tarwin/decisions/dv/dv-147-replacement-backoff-timers-are-shell-owned-exact-tokens-46be4315")
enum DecisionDV147ReplacementBackoffTimersAreShellOwned46BE4315 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Replacement-backoff timers are shell-owned exact tokens in `DriverRestartTimerQueue`: at most one live timer per node, rearming or cancellation retires every older generation, due tokens are popped once in deadline order with equal deadlines in insertion order, and launching or failing the binding implicitly cancels the timer through the effect batch itself. Superseded entries are lazily discarded and compacted once they outnumber live work rather than retained as restart history.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.5.4 specifies the backoff ladder but not timer ownership. A timer event is otherwise ambiguous after containment completion races a rearm, replacement launch or removal; exact generations make the stale event inert before it reaches the per-node orchestrator. The orchestrator already ignores impossible early starts, but dropping stale timer ownership in the shell avoids depending on that second line of defense. Bounded compaction is required by the workspace performance rule: restart traffic over years cannot leave one dead heap entry per superseded timer. Tests: `TimerQueueTests`; benchmark: `TimerQueueBenchmarkTests.testReplacementRescheduleCostDoesNotGrowMateriallyWithUnrelatedTimers`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2954, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
