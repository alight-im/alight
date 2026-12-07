import DocKit

/// DocKit conversion of `PW-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-018 — System-sleep admission consumes the folded TimerWakePlan produced by the serialized…", path: "tarwin/decisions/pw/pw-018-system-sleep-admission-consumes-the-folded-timerwakeplan-3e94dda0")
enum DecisionPW018SystemSleepAdmissionConsumesTheFolded3E94DDA0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System-sleep admission consumes the folded `TimerWakePlan` produced by the serialized ordinary timer queues in addition to the separate process-surviving `Power.scheduleWake` registry. A future `.atBoot` plan may be programmed as the low-power wake; a plan at or before the current Boot time is already a pending wake source and blocks admission until drained, and `.unavailable` blocks admission because entering deep idle would silently discard a wake-marked timer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 makes every timer flagged as a wake source a system wake source, while tarwin-time owns the actual ordinary timer queues and already computes the exact clock-domain-specific wake plan. Passing the folded plan across the package boundary keeps timer ownership in tarwin-time, avoids duplicating UTC/monotonic clock reasoning in tarwin-power, and makes the admission decision atomic with wake-lock and power-alarm policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1112, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
