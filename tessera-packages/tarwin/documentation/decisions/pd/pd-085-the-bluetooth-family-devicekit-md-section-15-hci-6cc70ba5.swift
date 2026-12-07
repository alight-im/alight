import DocKit

/// DocKit conversion of `PD-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-085 — The Bluetooth family (DeviceKit.md section 15: \"HCI transports over UART, USB, SDIO…", path: "tarwin/decisions/pd/pd-085-the-bluetooth-family-devicekit-md-section-15-hci-6cc70ba5")
enum DecisionPD085TheBluetoothFamilyDevicekitMdSection6CC70BA5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `Bluetooth` family (DeviceKit.md section 15: "HCI transports over UART, USB, SDIO, PCIe", used by "the Bluetooth service, which runs the host stack") is defined in `drivers/usb-bluetooth` as the target `BluetoothTransport`, beside its first driver as `Serial`, `Network` and `Audio` were (PD-062, PD-073, PD-079). An endpoint is a transport and nothing above it: a description (the largest data packet it takes), counters, a wake for the stream, and the stream, an A.4 ring pair of 64-byte records carrying HCI packets whole, header first, as runs of records of at most 56 bytes each marked as continued or last. The kinds are the UART transport's packet indicators (command 1, data 2, event 4). Isochronous data, which the USB transport carries in the bulk pipes, travels as data: its header has the same length and the same place for its length, and the service tells the two apart by connection handle as the controller does. The driver sends no HCI command of its own, not even Reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md names the family, its transports and its client and gives it no interface; Tarwin.md 4.2 puts Bluetooth among the user-space drivers and the host stack in a service. A transport that sent commands would have to share the controller's command flow control with the service.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2581, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
