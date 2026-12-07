import DocKit

/// DocKit conversion of `PW-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-020 — SystemSleep.admit requires an explicit TimerWakePlan argument rather than defaulting to .none.", path: "tarwin/decisions/pw/pw-020-systemsleep-admit-requires-an-explicit-timerwakeplan-821246db")
enum DecisionPW020SystemsleepAdmitRequiresAnExplicitTimerwakeplan821246DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SystemSleep.admit` requires an explicit `TimerWakePlan` argument rather than defaulting to `.none`. A caller must deliberately state that every serialized ordinary timer queue was folded and none requires a low-power wake, or pass the resulting plan.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 makes wake-marked ordinary timers part of suspend correctness. A default `.none` would make the easiest integration path silently discard that evidence; requiring the argument cannot prove the caller folded every queue, but it makes omission impossible at the API boundary while `.none` remains the honest result for monotonic/CPU-time-only or empty queue sets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1114, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
