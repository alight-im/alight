import DocKit

/// DocKit conversion of `PW-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-019 — WakeAlarms.sleepWakePlan(including:) is the canonical fold of ordinary wake-marked…", path: "tarwin/decisions/pw/pw-019-wakealarms-sleepwakeplan-including-is-the-canonical-fold-9e0b3558")
enum DecisionPW019WakealarmsSleepwakeplanIncludingIsTheCanonical9E0B3558 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `WakeAlarms.sleepWakePlan(including:)` is the canonical fold of ordinary wake-marked timer queues with process-surviving power alarms. The resulting `TimerWakePlan` is the single value used both by SystemSleep admission and by the platform when programming its low-power wake alarm; the earliest Boot instant wins and `.unavailable` is sticky.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 treats all wake timers as one wake-source class. Giving admission and platform programming separate computations would allow them to disagree about which wake is nearest or whether one is unavailable; one canonical composition makes the comparison total, remains constant-time through the existing alarm window-end heap, and does not require tarwin-power to inspect tarwin-time's private timer queues.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1113, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
