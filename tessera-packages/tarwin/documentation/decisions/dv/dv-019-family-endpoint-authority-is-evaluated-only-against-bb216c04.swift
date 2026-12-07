import DocKit

/// DocKit conversion of `DV-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-019 — Family endpoint authority is evaluated only against authenticated typed principals.", path: "tarwin/decisions/dv/dv-019-family-endpoint-authority-is-evaluated-only-against-bb216c04")
enum DecisionDV019FamilyEndpointAuthorityIsEvaluatedOnlyBB216C04 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Family endpoint authority is evaluated only against authenticated typed principals. `Backlight` belongs to MosaicDisplay because it is part of display-panel control; bus and platform families (`I2C`, `I3C`, `SPI`, `UART`, `GPIO`, `SDIO`, clocks, regulators, resets, pin control, power domains, interconnect, mailbox and RTC) accept only driver principals whose launch grant covers a manifest `uses` declaration. `UsbDevice` accepts either such a driver principal or an application with exact USB vendor/product entitlement plus current user consent; `Serial` uses the same USB vendor/product evidence. Unknown families and every other principal combination are refused with DK-0040.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §18.4 gives the authority classes but not machine-checkable service identities for every family, while §§8.1, 10.2, 10.3 and 14.3 make drivers the consumers of bus and platform endpoints. Requiring the launch-time `uses` grant preserves least authority; exact USB properties are the only registered vendor/product identity common to both named application-facing families. Fail-closed unknown families follow §15's rule that unsupported classes have no family in the current Driver API version.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1127, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
