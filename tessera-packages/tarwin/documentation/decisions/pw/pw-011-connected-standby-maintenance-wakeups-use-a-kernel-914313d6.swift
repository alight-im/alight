import DocKit

/// DocKit conversion of `PW-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-011 — Connected-standby maintenance wakeups use a kernel-internal periodic form in the same…", path: "tarwin/decisions/pw/pw-011-connected-standby-maintenance-wakeups-use-a-kernel-914313d6")
enum DecisionPW011ConnectedStandbyMaintenanceWakeupsUseA914313D6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Connected-standby maintenance wakeups use a kernel-internal periodic form in the same fixed WakeAlarms backing rather than the public one-shot `Power.scheduleWake` operation. A periodic registration keeps one generationed cancellation identity across expirations; delivery reinserts it at the next future period boundary before returning the due wake, so periods missed while asleep coalesce into one bounded maintenance wake rather than a catch-up backlog. Connected-standby admission must name that registration by ID: SystemSleep validates directly that it is live, periodic and still in the future rather than trusting a composition boolean or scanning the alarm queue. A zero period remains the one-shot form, and saturation at the end of representable Boot time retires rather than looping forever on `UInt64.max`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.1 requires periodic wake-ups in connected standby but does not define their representation. Reusing the fixed wake-alarm heaps gives the platform one earliest-window-end low-power wake program and bounded interrupt/resume work, while preserving distinct cancellation authority and avoiding unbounded catch-up completions after a long sleep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1105, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
