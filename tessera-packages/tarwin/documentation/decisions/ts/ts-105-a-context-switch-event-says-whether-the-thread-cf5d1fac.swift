import DocKit

/// DocKit conversion of `TS-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-105 — A context-switch event says whether the thread it takes off the CPU is still runnable…", path: "tarwin/decisions/ts/ts-105-a-context-switch-event-says-whether-the-thread-cf5d1fac")
enum DecisionTS105AContextSwitchEventSaysWhetherCF5D1FAC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A context-switch event says whether the thread it takes off the CPU is still runnable on that queue (`fromRunnable`): true after preemption or a yield, false when the thread blocked, was suspended, removed or exported, and false for idle. Together with the wake-up event and the switch that names the thread as `to`, these are the three transitions steal-time accounting for a virtual CPU's thread needs: descheduled while runnable or not, became runnable, scheduled. The scheduler reads the outgoing thread's state after the queue change has committed, by one identity lookup.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §23.7 requires steal-time accounting but does not say where the scheduler reports it. Steal time is the time a virtual CPU wanted to run and could not, so the accounting must tell a preempted thread from a blocked one, which the event did not say. Putting the fact on the existing event keeps one hook site (TS-100) and lets `tarwin-sched` stay independent of `tarwin-hv`; reading the committed state avoids threading a flag through every switch path, and the lookup is the constant-time hash probe every scheduler operation already uses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1615, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
