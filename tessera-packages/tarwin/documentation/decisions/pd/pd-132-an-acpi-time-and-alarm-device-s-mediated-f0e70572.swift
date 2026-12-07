import DocKit

/// DocKit conversion of `PD-132` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-132 — An ACPI Time and Alarm device's mediated DeviceSlot.firmwareCall table is fixed in ACPI…", path: "tarwin/decisions/pd/pd-132-an-acpi-time-and-alarm-device-s-mediated-f0e70572")
enum DecisionPD132AnAcpiTimeAndAlarmDeviceF0E70572 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An ACPI Time and Alarm device's mediated `DeviceSlot.firmwareCall` table is fixed in ACPI method order: service 0 `_GCP` (0 inputs, 1 output), 1 `_GRT` (0 inputs, 2 outputs), 2 `_SRT` (2 inputs, 1 output), 3 `_GWS` (1 input, 1 output), 4 `_CWS` (1 input, 1 output), 5 `_STP` (2 inputs, 1 output), and 6 `_STV` (2 inputs, 1 output). `_GRT` and `_SRT`'s fixed sixteen-byte time buffer is packed little-endian into two `UInt64` words, byte 0 in the low byte of the first word. Optional timer methods keep their table positions when firmware does not implement them; invoking one is `unsupported`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 and DV-016 admit only exact scalar firmware services, while ACPI 9.18's clock methods include a fixed sixteen-byte buffer. The buffer is not a memory reference and need not become one: packing it preserves the scalar isolation rule without inventing a variable marshalling format. A fixed table is required because the service wire carries only an index and no method metadata; keeping absent optional methods' positions prevents one firmware's table from changing the meaning of another's service number. `NativeClockFirmware` implements the driver side; the composition-side ACPI service binder remains integration work in the device layer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2911, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
