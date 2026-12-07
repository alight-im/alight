import DocKit

/// DocKit conversion of `PD-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-114 — DeviceKit.md 10.2 asks for a generic USB serial driver; most USB serial hardware is not…", path: "tarwin/decisions/pd/pd-114-devicekit-md-10-2-asks-for-a-generic-d42fcc96")
enum DecisionPD114DevicekitMd102AsksForD42FCC96 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        DeviceKit.md 10.2 asks for a generic USB serial driver; most USB serial hardware is not CDC ACM but a bridge chip with its maker's requests. `drivers/usb-serial` speaks three of them as dialects of the one driver (`UsbSerialDialect`): Silicon Labs CP210x, FTDI single-port chips (bcdDevice 4.00, 6.00, 9.00, 10.00: FT232B, FT232R, FT232H, FT-X) and WCH CH340/CH341, matched by the chip maker's vendor and product (`UsbSerialBridge.known`) at the score of a class match. Not spoken: PL2303, multi-port FTDI chips and the FT8U232AM (other divisor and port rules), and products that carry their own identity, which a product's own manifest entry would name. (Tarwin.md 5.3, 19; DeviceKit.md 10.2, 11.2)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2610, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
