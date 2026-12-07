import DocKit

/// DocKit conversion of `TS-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-053 — ThreadCpu and ProcessCpu timer queues are each bound to exactly one thread or process…", path: "tarwin/decisions/ts/ts-053-threadcpu-and-processcpu-timer-queues-are-each-bound-1863663a")
enum DecisionTS053ThreadcpuAndProcesscpuTimerQueuesAre1863663A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ThreadCpu and ProcessCpu timer queues are each bound to exactly one thread or process clock identity and are drained from scheduler accounting, not the architectural wake comparator. Their deadlines and slack are nanoseconds of consumed CPU time; the earliest closing coalesced window is exposed as a CPU-accounting checkpoint. For tickless programming that checkpoint converts to the earliest Monotonic instant at which continuous execution could reach it; preemption only makes the real checkpoint later and delivery still retests consumed CPU time. CPU timers program no system wake because CPU time cannot advance while the system is asleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 puts ThreadCpu and ProcessCpu in the clock table and section 17.2 says timer objects fire on a clock, but does not define how execution-time clocks interact with timer coalescing or sleep. Accounting-driven checkpoints are the only implementation that measures the specified clock rather than substituting wall time; a continuous-execution conversion is conservative and never fires the timer early because the CPU-clock test is authoritative. No wake alarm is useful or correct for a clock stopped by sleep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1181, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
