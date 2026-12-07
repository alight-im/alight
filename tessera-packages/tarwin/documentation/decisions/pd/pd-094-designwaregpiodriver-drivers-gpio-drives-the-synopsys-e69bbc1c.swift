import DocKit

/// DocKit conversion of `PD-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-094 — DesignWareGPIODriver (drivers/gpio) drives the Synopsys DesignWare APB GPIO controller.", path: "tarwin/decisions/pd/pd-094-designwaregpiodriver-drivers-gpio-drives-the-synopsys-e69bbc1c")
enum DecisionPD094DesignwaregpiodriverDriversGpioDrivesTheSynopsysE69BBC1C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DesignWareGPIODriver` (`drivers/gpio`) drives the Synopsys DesignWare APB GPIO controller. Lines are numbered `port * 32 + pin` whatever the ports' widths, so a line's number does not depend on how wide the ports before it are. Only port A's lines interrupt (the hardware's own limit). The register layout (standard, or the relocated interrupt block of `APMC0D81`) is decided by the driver from the node's identity, not by the environment; the ports' widths come from the environment (`designWareGPIODescription(deviceTree:path:)` reads them from a device tree: `ngpios` before `snps,nr-gpios`, 32 when neither is there). The controller has one interrupt for port A or one per line of port A; any other count refuses the start. Both-edge triggers use the both-edge register where the configuration register says the build has it and are otherwise followed: the line is an edge line whose polarity is pointed away from its current level, the latch is cleared before the polarity is pointed, and the level is read again afterwards and the polarity pointed again (at most 8 times per service) so no move between two register accesses is left unseen. Suspension masks every line but leaves detection on; resume programs everything again without clearing latches, and a followed line found at a level other than the one it was pointed away from is notified once (when it is unmasked, if its driver was not bound or still had a notification pending). Debounce is left as firmware set it and restored on resume.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Spec 5.3 and 19 and DeviceKit.md 10.3 do not describe any GPIO controller. The register map and the both-edge emulation are the DesignWare APB GPIO databook's and what Linux's `gpio-dwapb` does; the fixed stride matches the device tree binding, where each port is its own `gpio-controller` of up to 32 lines.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2590, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
