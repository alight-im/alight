import DocKit

/// DocKit conversion of `PD-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-102 — The printer class addresses GET_DEVICE_ID unlike every other interface request…", path: "tarwin/decisions/pd/pd-102-the-printer-class-addresses-get-device-id-unlike-c0f1e19f")
enum DecisionPD102ThePrinterClassAddressesGetDeviceC0F1E19F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The printer class addresses GET_DEVICE_ID unlike every other interface request (interface in the index's high byte). `UsbDeviceRingSession.permits` (`drivers/usb`) therefore lets an interface-scoped session send request type 0xA1, request 0 when the index's high byte is an interface it owns and that interface is of the printer class; without this a printer behind another interface (a scanner at interface 0) could not be identified by its driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2598, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
