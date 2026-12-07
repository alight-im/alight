import DocKit

/// DocKit conversion of `PD-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-098 — DeviceKit.md section 15 names the Printer family and its owner (the print service) but not its interface.", path: "tarwin/decisions/pd/pd-098-devicekit-md-section-15-names-the-printer-family-389e4094")
enum DecisionPD098DevicekitMdSection15NamesThe389E4094 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        DeviceKit.md section 15 names the `Printer` family and its owner (the print service) but not its interface. It is defined beside its first driver (`drivers/usb-printer`, target `PrinterDevice`), as PD-062 did for `Serial`. One endpoint is one channel, which is one IPP over USB interface; the channels of one printer share the parent device node and the same `PrinterIdentity`, and `description.channel` tells them apart. The stream carries bytes inline in 64-byte records (56 bytes each) with `drain` as the only tagged request; the HTTP and IPP inside are the print service's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2594, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
