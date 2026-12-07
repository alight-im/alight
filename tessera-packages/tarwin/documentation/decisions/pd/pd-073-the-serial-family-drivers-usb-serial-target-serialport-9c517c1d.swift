import DocKit

/// DocKit conversion of `PD-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-073 — The Serial family (drivers/usb-serial, target SerialPort) is a control interface…", path: "tarwin/decisions/pd/pd-073-the-serial-family-drivers-usb-serial-target-serialport-9c517c1d")
enum DecisionPD073TheSerialFamilyDriversUsbSerial9C517C1D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `Serial` family (`drivers/usb-serial`, target `SerialPort`) is a control interface (`SerialPortEndpoint`: description, state with counters, a wake for the stream) and one ring pair of 64-byte records between the driver and its client. A record carries up to 56 bytes inline, or one tagged request (line coding, control lines, break, drain) answered by one reply with the same tag (`done`, `unsupported`, `invalid`, `failed`), or the modem signals. A data record with bytes set past its count, or of an unknown kind, is refused and counted, not guessed at.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md lists `Serial` and its client but defines no interface; serial traffic is small and latency-bound, so bytes inline in the A.4 records need no shared buffer region or grant per port.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        §19; DeviceKit.md 11.2, A.4
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2569, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
