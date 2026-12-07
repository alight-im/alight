import DocKit

/// DocKit conversion of `PD-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-011 — Input reports from USB HID devices are timestamped with the xHCI microframe counter…", path: "tarwin/decisions/pd/pd-011-input-reports-from-usb-hid-devices-are-timestamped-dc039bdc")
enum DecisionPD011InputReportsFromUsbHidDevicesDC039BDC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Input reports from USB HID devices are timestamped with the xHCI microframe counter (125 µs units, extended past its 14-bit wrap by the driver) read when the completion is taken.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §13.2 asks for "hardware or interrupt-time timestamps" and §10.2 for "completion timestamps from the controller's frame counter"; xHCI transfer events carry no time, so the counter at interrupt service is the closest hardware time.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2327, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
