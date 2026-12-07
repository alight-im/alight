import DocKit

/// DocKit conversion of `AH-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-027 — Performance counters on the hosted machine (Performance.swift) count modelled execution, not host execution.", path: "tarwin/decisions/ah/ah-027-performance-counters-on-the-hosted-machine-performance-164a84bb")
enum DecisionAH027PerformanceCountersOnTheHostedMachine164A84BB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Performance counters on the hosted machine (`Performance.swift`) count modelled execution, not host execution. Each CPU has a fixed number of counters, programmed, read, stopped and released only by the thread executing for that CPU; `programPerformanceCounter` takes a free one for an event (cycles, instructions, branches) in user execution, kernel execution or both and fails when none is free. `execute(_:origin:)` is the CPU executing a stated amount of work in a mode: every enabled counter that counts in that mode advances and saturates. A counter programmed with a period samples: each time it passes the period the CPU takes the `.performance` interrupt, which is non-maskable, never nests, and whose handler reads `takePerformanceOverflow` (the counter, the whole periods passed, the mode that was executing). `execute` is a delivery point. `setPerformanceCounter(_:enabled:)` keeps the count and the position in the period, which is what a thread switch needs for a per-thread session. A `HostedPerformanceCounter` names one programming: its raw value is never zero, and after release or after its CPU went offline it names nothing, even when the same counter is programmed again. A released counter's untaken overflow is dropped. The port does not offer host hardware counters, statistical sampling extensions or frame-pointer walking of host frames; the call chain a handler samples is the modelled shadow stack (AH-024).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 gives `PerformanceSession` access to CPU performance counters and samples call chains, and `PerformanceSession` in tarwin-trace takes the program, read and release of a hardware counter from the architecture as a nonzero identifier, but a host thread has no counter the port can own on every host (the host's own are privileged or absent in virtual machines), and host instruction counts would make no test repeatable. Stated execution, in the manner of the predictor model of AH-023, lets the session, the scheduler's switch of per-thread counters and the sampling path run in a host test with exact expected counts. The profiling interrupt is non-maskable because section 18.1 delivers profiling as pseudo-NMI, so a sample can land in code that runs with interrupts masked. Refusing when no counter is free instead of multiplexing keeps a count exact. Per-CPU ownership follows the hardware, where the counter registers are those of the executing CPU; system-wide sessions program each CPU with a remote call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2035, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
