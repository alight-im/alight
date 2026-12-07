import DocKit

/// DocKit conversion of `PW-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-069 — The power and thermal paths log through KernelLog.report(_:cpu:at:) (package…", path: "tarwin/decisions/pw/pw-069-the-power-and-thermal-paths-log-through-kernellog-5d8e3f06")
enum DecisionPW069ThePowerAndThermalPathsLog5D8E3F06 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The power and thermal paths log through `KernelLog.report(_:cpu:at:)` (package `tarwin-power/log`, product `TarwinPowerLog`) with a `PowerLogEvent`: system state changes, refused sleeps, a pending recovery, the end of a shutdown, wake locks that expired or were revoked and devices the manager did not answer for under category `power`; changes of the thermal state in force, a refused frequency actuator and a programmed cluster maximum under `thermal`. The level comes from the event: routine transitions are the quietest, a refused or failed transition and an enforced thermal limit are louder, and what leaves the machine degraded (recovery pending, an unanswered device, thermal input that cannot be trusted, a refused actuator) is loudest; untrusted thermal input is never quieter than the Critical state. The entry is a short line of words and decimal numbers built in fixed storage, with no allocation, and neither the clock nor the text is evaluated for an event the log list does not record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.1 names `power` and `thermal` as kernel log categories and requires a disabled entry to cost one compare; §26 leaves what is logged open. The events are the values the package's own paths already produce, so a site adds no state of its own, and the suspend path, the thermal poll and an expiry timer can all log because nothing allocates or sleeps.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1853, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
