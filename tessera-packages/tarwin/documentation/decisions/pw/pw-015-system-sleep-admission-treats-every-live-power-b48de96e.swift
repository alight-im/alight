import DocKit

/// DocKit conversion of `PW-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-015 — System-sleep admission treats every live Power.scheduleWake alarm whose post-deadline…", path: "tarwin/decisions/pw/pw-015-system-sleep-admission-treats-every-live-power-b48de96e")
enum DecisionPW015SystemSleepAdmissionTreatsEveryLiveB48DE96E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System-sleep admission treats every live `Power.scheduleWake` alarm whose post-deadline tolerance window has ended as a pending wake source and refuses admission until the serialized alarm queue drains it. An alarm inside that window does not block admission because the platform can still program its window end as the low-power wake. This check is in addition to the separate connected-standby proof that the named maintenance registration is live, periodic and future.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 makes wake timers wake sources. Entering suspend after the latest representable wake instant can leave no future timer interrupt to wake the machine, while permitting the slack window preserves timer coalescing and draining first preserves the exact deadline-order completion semantics. The general queue-head check is constant-time and does not weaken the distinct maintenance-wake validation required for connected standby.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1109, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
