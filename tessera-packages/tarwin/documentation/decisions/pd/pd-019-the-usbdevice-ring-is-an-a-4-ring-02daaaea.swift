import DocKit

/// DocKit conversion of `PD-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-019 — The UsbDevice ring is an A.4 ring pair with 64-byte records plus a transfer region both sides map.", path: "tarwin/decisions/pd/pd-019-the-usbdevice-ring-is-an-a-4-ring-02daaaea")
enum DecisionPD019TheUsbdeviceRingIsAnA02DAAAEA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `UsbDevice` ring is an A.4 ring pair with 64-byte records plus a transfer region both sides map. A request record carries operation, endpoint, a 64-bit tag, the offset and length of its data in the region, the setup packet for control, and for isochronous the packet count and the offset of a packet table (one word per packet: length in, `status << 24 | bytes` out). A completion carries status, endpoint, operation, tag, bytes moved, the controller microframe and a detail word. Operations are control, transfer (bulk and interrupt), isochronous, cancel, clear-halt and set-interface. The exact layout is in `drivers/usb/Sources/UsbDeviceRing/Wire.swift`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 requires the family "through a ring" and Tarwin A.4 fixes the ring but not the records. Data in a shared region instead of in records lets one 64-byte record describe a megabyte transfer and keeps the copy count at one per direction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2335, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
