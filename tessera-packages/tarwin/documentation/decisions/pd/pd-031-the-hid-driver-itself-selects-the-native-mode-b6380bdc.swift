import DocKit

/// DocKit conversion of `PD-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-031 — The HID driver itself selects the native mode of a precision touchpad or multi-touch…", path: "tarwin/decisions/pd/pd-031-the-hid-driver-itself-selects-the-native-mode-b6380bdc")
enum DecisionPD031TheHidDriverItselfSelectsTheB6380BDC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The HID driver itself selects the native mode of a precision touchpad or multi-touch screen at bring-up, before the device is published: Input Mode 3 when the descriptor has a Touch Pad application (with Surface Switch and Button Switch both on), otherwise Input Mode 2 when it has a Touch Screen application. Each feature report holding one of these controls is read, changed in those controls only and written back; a report that cannot be read is written from zeroes. A device that refuses is still published and `nativeMode` says `refused`; a device that disappears meanwhile is not published. `selectNativeMode()` repeats it for a bus binding whose device may have lost the setting. The node's `hid.usagePage` and `hid.usage` name the first Touch Pad, else Touch Screen, else Pen or Digitizer application when there is one, and the first application otherwise. Selective reporting afterwards is the input service's, through the family's feature reports.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §13.2 item 4 makes these kinds first-class but item 1 has drivers pass reports through unchanged, and such devices imitate a mouse until the host asks otherwise (HID Usage Tables, Digitizers page, Device Configuration). Only the driver holds the device before the input service exists for it, and every bus binding (USB, I2C, Bluetooth) needs the same step, so it lives in the bus-independent half. Their descriptors put the compatibility mouse first, so naming the node by the first application would publish a touchpad as a mouse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2346, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
