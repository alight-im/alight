import DocKit

/// DocKit conversion of `PD-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-027 — The clock driver's wake alarm outlives the driver only when the system wants it to…", path: "tarwin/decisions/pd/pd-027-the-clock-driver-s-wake-alarm-outlives-the-194025d9")
enum DecisionPD027TheClockDriverSWakeAlarm194025D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The clock driver's wake alarm outlives the driver only when the system wants it to: `suspend` closes the time service but leaves the alarm armed (it is the wake source the manifest names); `stop` for update, shutdown or a requested restart leaves it armed; `stop` for unbind and `prepareForRemoval` cancel it; `stop` because the device was removed touches no hardware and the endpoint answers `deviceRemoved` from then on. A clock whose slot has no interrupt keeps time, refuses alarms as unsupported and sets `power.wakeCapable` false. Starting a clock disarms an alarm left by whoever ran before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 14.3 gives the family one wake alarm and section 16 the suspend order, without saying what a stopping driver owes the alarm. An alarm set for power-off wake must survive shutdown; one left behind by an unbound driver would wake a system nobody asked to wake.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2343, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
