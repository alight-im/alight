import DocKit

/// DocKit conversion of `PD-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-095 — The UsbTypeC family (DeviceKit.md 14.1) is defined beside its first driver in…", path: "tarwin/decisions/pd/pd-095-the-usbtypec-family-devicekit-md-14-1-is-444f51f9")
enum DecisionPD095TheUsbtypecFamilyDevicekitMd14444F51F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The `UsbTypeC` family (DeviceKit.md 14.1) is defined beside its first driver in `drivers/usb-typec`, as the other device families whose owner is a driver are (PD-079, PD-085, PD-089). It is one endpoint per port controller with ports numbered from zero. A port's reading (`UsbTypeCPort`) is held by the driver with a generation, like the power devices' (`Sampled`), and holds the port's capabilities, its alternate modes, the connection (roles, partner kind, power mode, source capabilities as decoded Power Delivery objects, the contract in millivolts and milliamperes, cable, partner modes and the mode in use) and the last request with its outcome. A request (role swap, entering or leaving an alternate mode, a reset) is queued and returns an identifier at once; its end is read from the port's reading, and a port carries one request at a time. The family carries no policy: which role or mode to ask for is the power service's decision (DeviceKit.md 14.1).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2591, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
