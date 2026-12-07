import DocKit

/// DocKit conversion of `PD-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-061 — The UsbDevice endpoint on a USB interface node reaches the whole function that…", path: "tarwin/decisions/pd/pd-061-the-usbdevice-endpoint-on-a-usb-interface-node-f1bbe982")
enum DecisionPD061TheUsbdeviceEndpointOnAUsbF1BBE982 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `UsbDevice` endpoint on a USB interface node reaches the whole function that interface leads, not the one interface: the range of an Interface Association Descriptor whose first interface it is, and the subordinate interfaces its CDC Union descriptor names (`usbFunctionInterfaces`, `drivers/usb/Sources/UsbHost/Functions.swift`), limited to interfaces the configuration has. An interface that another one leads still has its own node, with a scope of itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit 10.2 publishes one node per interface and says nothing of functions that span several. A communication function's driver binds to the control interface and its frames travel the data interface, so a scope of one interface left the generic network class driver (PD-057) unable to run from the node it matches.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2512, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
