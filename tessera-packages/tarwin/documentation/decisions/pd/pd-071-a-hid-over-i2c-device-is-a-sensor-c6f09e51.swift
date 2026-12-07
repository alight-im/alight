import DocKit

/// DocKit conversion of `PD-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-071 — A HID over I2C device is a sensor hub when its report descriptor parses and every…", path: "tarwin/decisions/pd/pd-071-a-hid-over-i2c-device-is-a-sensor-c6f09e51")
enum DecisionPD071AHidOverI2cDeviceIsC6F09E51 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A HID over I2C device is a sensor hub when its report descriptor parses and every application collection in it is of the Sensors page (`HIDSensorLayout.describesSensors`); `I2CHIDDriver` then brings it up as `I2CHIDSensorDevice` and registers `Sensors` on the node instead of `Input`, with a ring from `I2CHIDEnvironment.sensorStream()`. Anything else, a descriptor that mixes sensor and input collections included, stays an input device. On `suspend` the hub's sensors go to their suspended states first; the device is put in its I2C sleep state (SET_POWER) only when no enabled sensor was asked to wake the system, otherwise it stays on with only those sensors reporting, its interrupt left masked and served by `resume`. A device that resets itself gets every request written again. `stop` switches every sensor off and then puts the device to sleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The firmware identifiers (`PNP0C50`, `hid-over-i2c`) are the same for a touchpad and a hub, so only the descriptor can tell them apart; the node has one driver, so one driver offers either family. HID over I2C's sleep state lets a device stop sampling, which would silence a wake sensor. A mixed device would need both families on one node and one report stream split in two; none is known, and serving it as input loses nothing that worked before.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocMarkdown(#"""
        DeviceKit.md 13.3 (sensor drivers provide `Sensors`; wake-up sensors can wake the system) and 6.4 name HID over I2C but not how a hub is told from an input device, nor what sleep means for a hub with a wake sensor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2567, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
