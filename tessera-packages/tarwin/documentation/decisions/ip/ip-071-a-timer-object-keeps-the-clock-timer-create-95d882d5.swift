import DocKit

/// DocKit conversion of `IP-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-071 — A timer object keeps the clock Timer.create names.", path: "tarwin/decisions/ip/ip-071-a-timer-object-keeps-the-clock-timer-create-95d882d5")
enum DecisionIP071ATimerObjectKeepsTheClock95D882D5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A timer object keeps the clock `Timer.create` names. `TimerTable` is driven with Monotonic instants and holds the total time slept (Boot minus Monotonic), which the kernel reports on resume through `systemSlept(for:)`; a Boot timer's deadline, window end and reported fire instant are Boot instants, and `nextDeadline` converts the earliest Boot window end to the Monotonic instant at which it closes if the system stays awake. Each clock has its own exact-deadline and window-end heap, and armed Boot wake sources share a fifth heap whose top, `nextWakeBoot`, is the sleep wake alarm; armed Monotonic wake sources are only counted (`monotonicWakeSources`) so the kernel can refuse the sleep per TS-088. All five heaps live inline in the fixed timer slots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 defines Boot as including sleep and section 17.2 requires wake-source timers to wake the system while others are deferred, but neither says how a timer object table driven by the per-CPU Monotonic comparator represents Boot deadlines. Keeping one sleep offset makes a sleep cost O(1) regardless of armed timers, and the separate wake heap answers the wake-alarm query without scanning non-wake timers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1801, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
