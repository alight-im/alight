import DocKit

/// DocKit conversion of `OB-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-051 — Started sessions live in one machine-wide table in memory the composition provides…", path: "tarwin/decisions/ob/ob-051-started-sessions-live-in-one-machine-wide-table-d29719fc")
enum DecisionOB051StartedSessionsLiveInOneMachineD29719FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Started sessions live in one machine-wide table in memory the composition provides (`CounterSessions`): a power of two of 8 to 65,536 records, found by target through groups of eight keys that share a cache line, so a context switch reads one group for the incoming thread and one for its process whatever the number of sessions, and reads none when no thread or process session is started. At most eight sessions can be started on one thread or process, or system-wide, less whatever other targets hashing to the same group have taken; a start past that is refused. A session's token carries its record's generation, so a token outlives its session without ever naming another. Each CPU owns its counters (`CpuCounters`): a thread or process session holds a counter only while its target runs there, a system session holds one on every CPU. Counts are folded into the session's total when the counter is taken away, at each overflow, at each timer tick for system sessions, and when the session is read on that CPU; a system session's total read on one CPU is therefore at most one tick behind on the others. Stopping closes the session, then makes every CPU still counting for it let go (a remote call that runs `reap`) before the total is answered and the record freed; if a CPU cannot be reached the session stays closed and a later stop finishes it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 says what a session gives access to, not how counting follows a thread across CPUs. The context switch is the hot path, so its cost must not grow with sessions (performance rule; measured flat from 16 to 40,000 sessions). A fixed group instead of probing keeps the lookup at one cache line and makes the per-target limit explicit rather than a function of table load. Folding at the tick bounds staleness without a cross-CPU read on every session read. Freeing a record while a CPU still adds to it would give the next session the old one's events, hence the reference each CPU holds and the two-step stop.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 441, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
