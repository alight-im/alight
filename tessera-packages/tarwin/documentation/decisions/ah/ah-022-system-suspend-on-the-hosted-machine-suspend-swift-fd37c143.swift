import DocKit

/// DocKit conversion of `AH-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-022 — System suspend on the hosted machine (Suspend.swift).…", path: "tarwin/decisions/ah/ah-022-system-suspend-on-the-hosted-machine-suspend-swift-fd37c143")
enum DecisionAH022SystemSuspendOnTheHostedMachineFD37C143 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System suspend on the hosted machine (`Suspend.swift`). `parkSecondaryCPUs(withinHostNanos:)` sends every other running CPU a maskable park interrupt; the handler sees it as `.park`, then the CPU parks, executing nothing and taking no interrupt, until `resumeSecondaryCPUs`, a stop of either class or a reset. A CPU that does not take the park within the bound fails the call and every CPU already parked runs again. Remote calls skip a parked CPU and its translation cache is flushed when it leaves the park. `enterMemorySelfRefresh` succeeds only for the CPU that parked the others and only while every other CPU is offline, parked or stopped; while it lasts no CPU can be brought online and the parked ones cannot be resumed. `waitForWake` is the suspended idle: it ends for a pending line or message vector marked `setWakeCapable`, the wake alarm, an inter-processor interrupt, any non-maskable interrupt, a `kickWake` or a reset; the CPU's own deadline comparator and device interrupts not marked as wake sources stay pending and do not end it. The machine has one wake alarm, aimed at one CPU, one-shot, delivered as its own interrupt source. `HostedSuspendHardware` offers these in the shape of the machine-only members of tarwin-power's `SuspendPlatform`; a CPU that goes offline in the middle of its own suspend ends it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.1 names the state (CPUs in their deepest idle state, memory in self-refresh, wake on configured interrupts) and section 26.2 names the wake sources (wake-capable device interrupts, timers flagged as wake sources) without saying how an architecture port reaches them. A maskable park lets a CPU finish what it does with interrupts masked, and the bound turns one that never unmasks into a failed suspend instead of a hang. A parked CPU still takes a stop so a panic or reset during suspend halts it. An ordinary scheduler timer must not end a suspend, so the comparator is not a wake source and the flagged timer is a separate alarm; the kick stays pending until an idle consumes it, which is what the wake gate needs across its final check. The machine refuses the steps out of order so a caller's mistake is a refused step rather than CPUs running on memory in self-refresh.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2030, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
