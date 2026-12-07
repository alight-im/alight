import DocKit

/// DocKit conversion of `PD-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-109 — The SmartCard family (DeviceKit.md 14.4 item 3) is named but not specified.", path: "tarwin/decisions/pd/pd-109-the-smartcard-family-devicekit-md-14-4-item-8daebeee")
enum DecisionPD109TheSmartcardFamilyDevicekitMd148DAEBEEE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The `SmartCard` family (DeviceKit.md 14.4 item 3) is named but not specified. It is defined beside its first driver in `drivers/usb-ccid` (`SmartCardDevice`): one endpoint is one reader with numbered slots; `state`, `powerOn`, `powerOff`, `transmit`, `takeResponse`, `cancel`. The endpoint carries command and response APDUs (ISO/IEC 7816-4) whatever protocol the card speaks; nothing waits, a slot does one thing at a time, and the driver signals the client when a slot's state moved. `insertions` counts cards per slot so a client knows whether the card it spoke to is still the one there.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2605, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
