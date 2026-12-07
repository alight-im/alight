import DocKit

/// DocKit conversion of `PW-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-035 — Power.scheduleWake checks tessera.power.wake, then the port handle, then reserves one…", path: "tarwin/decisions/pw/pw-035-power-schedulewake-checks-tessera-power-wake-then-the-4933312f")
enum DecisionPW035PowerSchedulewakeChecksTesseraPowerWake4933312F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Power.scheduleWake` checks `tessera.power.wake`, then the port handle, then reserves one completion on the port, then registers the alarm with the kernel's reference to the port rather than the caller's handle. Delivery takes due alarms earliest first, at most a caller-given number per pass, and hands each to the kernel composition, which resumes or relaunches the process and posts the reserved completion. Cancelling through the port returns the reservation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The wake must outlive the process (LibTessera §18.2), so nothing the alarm holds may be a name in the process's handle table, and the completion it owes must already have room. Bounding one delivery pass keeps a resume with many overdue alarms from running unbounded in the timer path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1819, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
