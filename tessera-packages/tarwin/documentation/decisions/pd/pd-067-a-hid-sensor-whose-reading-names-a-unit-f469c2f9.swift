import DocKit

/// DocKit conversion of `PD-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-067 — A HID sensor whose reading names a Unit item the driver has no conversion for, or whose…", path: "tarwin/decisions/pd/pd-067-a-hid-sensor-whose-reading-names-a-unit-f469c2f9")
enum DecisionPD067AHidSensorWhoseReadingNamesF469C2F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A HID sensor whose reading names a Unit item the driver has no conversion for, or whose type is not a kind of PD-066, is not offered (`HIDSensorLayout.unserved` says why). Where the HID Sensor Usages tables name an encoding differently from what HID 1.11 6.2.2.7 makes of the same nibbles (0xE011 as m/s², 0xE1F1 as pascal), the tables' name is used. The usage and unit numbers were written from the tables as recalled and are not checked against a captured descriptor. A number in an unknown unit is not a measurement; failing closed costs a sensor, guessing costs wrong data. Firmware is written against the sensor tables' names.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 2.4 (devices are not trusted) and 13.3; the spec does not say how HID units map.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2563, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
