import DocKit

/// DocKit conversion of `TS-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-059 — Monotonic timers never program a system sleep wake, even when their object is marked as a wake source.", path: "tarwin/decisions/ts/ts-059-monotonic-timers-never-program-a-system-sleep-wake-bcde920f")
enum DecisionTS059MonotonicTimersNeverProgramASystemBCDE920F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Monotonic timers never program a system sleep wake, even when their object is marked as a wake source. Monotonic does not advance during sleep, so sleep cannot carry such a timer across its deadline; Boot and UTC are the wake-alarm clock domains. A Monotonic timer still programs the per-CPU architectural comparator while the system is awake. This supersedes TS-009's refusal of system sleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 defines Monotonic as stopping during system sleep while section 17.2 does not carve out clock domains for wake sources. Applying wake-source semantics only where the clock can advance avoids the incorrect alternatives of blocking sleep for every Monotonic wake-source timer or converting the deadline into Boot time, which would fire the Monotonic timer early in its own clock domain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1187, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
