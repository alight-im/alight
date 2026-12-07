import DocKit

/// DocKit conversion of `PD-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-069 — HIDSensorHub switches every sensor off at bring-up (reporting state no-events, power…", path: "tarwin/decisions/pd/pd-069-hidsensorhub-switches-every-sensor-off-at-bring-up-89f7f0e9")
enum DecisionPD069HidsensorhubSwitchesEverySensorOffAt89F7F0E9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HIDSensorHub` switches every sensor off at bring-up (reporting state no-events, power state off, or low power where off is not offered) and passes on no report of a sensor the service has not enabled. `configure` reads the feature report, changes only report interval, report latency, reporting state, power state and change sensitivities (set to their lowest, so the sensor reports at the rate asked and thresholds stay the service's), writes it and reads back what the sensor took; a rate is clamped to the sensor's interval range. A feature report that cannot be read (other than device removal) is written from zeros and the requested values stand in for the read-back. Wake is refused on a sensor whose reporting state does not offer all-events-wake; `suspend` leaves wake sensors reporting in standby-with-wake (full power where not offered) and switches the rest off. No sensor draws power or produces data nobody asked for; read-modify-write keeps vendor fields intact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 13.3 items 2 and 3 say the service configures rates and batching and that wake-up sensors can wake the system; the HID mechanics are not specified.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2565, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
