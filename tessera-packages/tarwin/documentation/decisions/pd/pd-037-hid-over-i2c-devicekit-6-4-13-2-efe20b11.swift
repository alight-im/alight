import DocKit

/// DocKit conversion of `PD-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-037 — HID over I2C (DeviceKit 6.4, 13.2) is specified only by name.", path: "tarwin/decisions/pd/pd-037-hid-over-i2c-devicekit-6-4-13-2-efe20b11")
enum DecisionPD037HidOverI2cDevicekit64EFE20B11 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        HID over I2C (DeviceKit 6.4, 13.2) is specified only by name. `I2CHIDDriver` matches `acpi.hid`/`acpi.cid` `PNP0C50` and `ACPI0C50` and `dt.compatible` `hid-over-i2c` at score 400 (generic class driver), implements protocol 1.0 and refuses any other `bcdVersion`. The HID descriptor's register and the interrupt come from `I2CHIDEnvironment` (firmware: `_DSM` function 1, `hid-descr-addr`). Bring-up is SET_POWER on, RESET, then a wait of at most 5 s for the device's zero-length acknowledgement, discarding anything else read meanwhile; a device that does not acknowledge is not started. Each interrupt delivery is one input read. A length the device may not send, or a failed read, is counted; 8 in a row get the device one RESET, 8 more and it is given up: its interrupt is left masked and nothing more is sent to it. A zero length at run time is a reset of the device's own making, after which native mode (precision touchpad, touch screen) is selected again. Output reports go to the output register when the device declares one and by SET_REPORT otherwise; report IDs of 15 and above use the third command byte. SET_IDLE and SET_PROTOCOL are not sent. Every suspended power state is the protocol's one sleep state; an interrupt taken while suspended is left masked and served on resume. The driver registers `Input` on its own node and leaves `power.wakeCapable` to whoever described the node.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The protocol is level-triggered: a device that cannot be read keeps its line up, so without a bound the driver would spin; one reset is what the protocol offers for recovery and a second failure shows it did not help. The 5 s limit is the protocol's own for a reset. Reading once per delivery keeps the cost of a report at one transaction (benchmark `testReportCostStaysFlat`) and lets the kernel's masking pace a flooding device. Devices report on change and have no boot protocol on this bus, so the optional requests add nothing. Whether the device's interrupt can wake the system is a property of the board's wiring, which only firmware knows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2447, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
