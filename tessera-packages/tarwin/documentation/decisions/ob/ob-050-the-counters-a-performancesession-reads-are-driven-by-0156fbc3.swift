import DocKit

/// DocKit conversion of `OB-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-050 — The counters a PerformanceSession reads are driven by tarwin-trace/counters (TarwinCounters).", path: "tarwin/decisions/ob/ob-050-the-counters-a-performancesession-reads-are-driven-by-0156fbc3")
enum DecisionOB050TheCountersAPerformancesessionReadsAre0156FBC3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The counters a `PerformanceSession` reads are driven by `tarwin-trace/counters` (`TarwinCounters`). A session selects one event: cycles, instructions retired, branches, branch mispredictions, cache references, cache misses, or a raw event number of the CPU's unit; whether it counts user mode, the kernel or both; and a sampling period, zero for none. The selection crosses a call as one word (event in bits 0 to 7, user in bit 8, kernel in bit 9, all other bits zero) with the raw number and the period as two more words. A thread or process session counts user mode only; counting the kernel needs the system scope. A period is zero or between 4,096 and 2^31 events. A raw number may name an event and its qualifiers but never a unit's enable, privilege or interrupt bits. An event the CPU does not have, or more sessions than the CPU has counters, leaves the session started with its `unscheduled` count raised each time it could not be given a counter, so a reader can tell a partial total from a whole one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 gives access to "CPU performance counters" without naming events or how a session chooses one. The six named events are the ones all three architectures define (Arm's common events, Intel's architectural events, the SBI's general hardware events); the raw number reaches everything else without the kernel carrying per-model event tables. An owner's session may not observe the kernel because section 28.3 gives an owner its own thread or process, and kernel work done on its behalf times other processes' data; the `Debug` resource is the authority the section names for more. The period floor bounds the interrupt rate one session can cause; the ceiling keeps every start value within what a counter that sign-extends 32-bit writes can load. Refusing a start because a counter is busy on some CPU would make starting depend on what other CPUs run at that instant.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 440, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
