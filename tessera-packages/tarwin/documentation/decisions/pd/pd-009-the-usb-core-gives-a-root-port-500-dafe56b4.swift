import DocKit

/// DocKit conversion of `PD-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-009 — The USB core gives a root port 500 mA (USB 2) or 900 mA (USB 3), a port of a…", path: "tarwin/decisions/pd/pd-009-the-usb-core-gives-a-root-port-500-dafe56b4")
enum DecisionPD009TheUsbCoreGivesARootDAFE56B4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The USB core gives a root port 500 mA (USB 2) or 900 mA (USB 3), a port of a self-powered hub the same, and a port of a bus-powered hub one unit load (100 mA, 150 mA for USB 3); it selects the first configuration, in descriptor order, that fits. A device that cannot be enumerated or fits no budget is reported as refused once and not retried until it is unplugged. A serial-number string is published only if it is well-formed UTF-16 without control characters and fits the identity limit; otherwise the device is published without a serial.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 names power budgeting and configuration selection without numbers; these are the USB 2.0/3.2 limits. Retrying a failing device forever costs bus time for nothing. A serial is identity evidence (Tarwin §19 stable identity), so a doubtful one must not distinguish or merge devices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2325, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
