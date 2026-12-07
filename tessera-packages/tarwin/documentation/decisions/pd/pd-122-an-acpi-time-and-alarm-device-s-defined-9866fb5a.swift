import DocKit

/// DocKit conversion of `PD-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-122 — An ACPI Time and Alarm device's defined _GCP bits are published by its clock driver as…", path: "tarwin/decisions/pd/pd-122-an-acpi-time-and-alarm-device-s-defined-9866fb5a")
enum DecisionPD122AnAcpiTimeAndAlarmDevice9866FB5A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An ACPI Time and Alarm device's defined `_GCP` bits are published by its clock driver as `acpi.timeAlarmCapabilities`: bits 0 through 8 exactly as ACPI 6.4 assigns them, including expiration-status validity in S4/S5 and each timer's S4/S5 reach on AC or DC. Bits outside that mask are reserved and are not carried. `power.wakeCapable` remains the generic boolean and the alarm operation itself keeps no target sleep state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md section 16.4 requires drivers to declare wake events so the power service can decide what to arm for each sleep, but neither it nor Tarwin.md says how the Time and Alarm device's per-power-source reach is represented. Publishing ACPI's evidence under `acpi.*` follows PD-121's split of generic wake facts from ACPI routing facts. Masking reserved bits keeps firmware noise from becoming policy while preserving every fact the current ACPI contract defines; the operation is unchanged because the client arms one instant and the power service, not the device driver, chooses the system sleep state. `TimeAlarmTests` covers publication, the sleep-state meanings and rejection of reserved bits.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2737, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
