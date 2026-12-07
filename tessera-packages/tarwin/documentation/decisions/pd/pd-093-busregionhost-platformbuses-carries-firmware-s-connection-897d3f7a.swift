import DocKit

/// DocKit conversion of `PD-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-093 — BusRegionHost (PlatformBuses) carries firmware's Connection fields to the GPIO and I2C driver families.", path: "tarwin/decisions/pd/pd-093-busregionhost-platformbuses-carries-firmware-s-connection-897d3f7a")
enum DecisionPD093BusregionhostPlatformbusesCarriesFirmwareSConnection897D3F7A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BusRegionHost` (`PlatformBuses`) carries firmware's Connection fields to the GPIO and I2C driver families. Controllers are attached by namespace path when their driver starts (the namespace is loaded before any driver runs) and looked up by the path in the descriptor, compared without the padding underscores source text omits. A write to a pin that is an input makes it an output at the written level; pins whose descriptor says input-only are refused. GenericSerialBus protocols are the SMBus ones as one I2C transfer (command byte, then data; reads after a repeated start); a block read asks for 33 bytes and believes a count of 1...32. Quick (0x02) and raw process call (0x0f) are answered with status 0x19 without a transfer. Bus failures become the status byte (no acknowledge 0x10, hardware 0x11, controller removed 0x17, refused request 0x19, anything else 0x07) rather than an AML error, so firmware's own error paths run; only a missing controller or a malformed request refuses the access. `_REG` is run by `ACPIPlatform.connectBus`, called by whoever attaches the controller.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Spec 5.3 and 19 leave firmware-to-driver operation regions open; ACPI 6.4 5.5.2.4.5-6 and 6.5.4 define the fields, the buffer and `_REG` but not the mapping to a bus driver. Status codes are the ones ACPICA and Linux's I2C handler report.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2589, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
