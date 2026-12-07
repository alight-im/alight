import DocKit

/// DocKit conversion of `PD-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-001 — Platform drivers (drivers/input, drivers/rtc, drivers/usb, drivers/platform) parse…", path: "tarwin/decisions/pd/pd-001-platform-drivers-drivers-input-drivers-rtc-drivers-usb-7db240d7")
enum DecisionPD001PlatformDriversDriversInputDriversRtc7DB240D7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Platform drivers (`drivers/input`, `drivers/rtc`, `drivers/usb`, `drivers/platform`) parse every device-supplied structure fail-closed and bounded: a HID report descriptor over 4096 bytes, with more than 1024 fields, 16 nested collections, an 8-deep global stack, a report over 4096 bytes, mixed ID/no-ID reports, or any reserved item is refused whole and the device is not published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19 treats devices as untrusted and is silent on HID limits. Refusing is safest; the bounds exceed every shipping descriptor and keep parse cost and memory fixed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2151, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
