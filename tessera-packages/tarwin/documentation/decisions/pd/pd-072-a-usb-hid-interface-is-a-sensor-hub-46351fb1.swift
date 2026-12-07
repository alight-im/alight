import DocKit

/// DocKit conversion of `PD-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-072 — A USB HID interface is a sensor hub by the rule of PD-071 (its report descriptor parses…", path: "tarwin/decisions/pd/pd-072-a-usb-hid-interface-is-a-sensor-hub-46351fb1")
enum DecisionPD072AUsbHidInterfaceIsA46351FB1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A USB HID interface is a sensor hub by the rule of PD-071 (its report descriptor parses and every application collection is of the Sensors page). `XHCIHostDriver` (`drivers/usb`) then brings it up as `UsbHIDSensorDriver` and registers `Sensors` on the interface's node instead of `Input`, with a ring from `UsbHostEnvironment.sensorStream(device:interface:)`; when no ring is given the interface is published unbound like any other. Samples are stamped with the controller's microframe counter, as input reports are. On system sleep every hub's sensors go to their suspended states before the bus is suspended, so a sensor asked to wake keeps reporting and the device wakes the system by USB remote wakeup; a hub that refuses is logged and the bus is suspended all the same. On resume the requests are written again once the interrupt pipes are listening. On `stop` of a running controller every sensor is switched off before the controller halts. A hub that was unplugged, or enumerated again because the controller lost its state in sleep, is a new hub with nothing asked of it: the old endpoint answers `deviceRemoved`. `configure` is refused while the device itself is suspended on the bus.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 13.3 says what the sensor service is offered, not which bus driver offers it or what a hub does across sleep; USB has no power command of its own for sensors, so the Sensors page properties are the only way to stop a hub sampling for nobody. A restored request on a re-enumerated device would bind an old client's request to what may be another device.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        §5.3, §19; DeviceKit.md 10.2, 13.3, 16.4
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2568, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
