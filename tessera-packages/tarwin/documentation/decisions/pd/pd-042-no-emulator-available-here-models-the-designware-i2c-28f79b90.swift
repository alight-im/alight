import DocKit

/// DocKit conversion of `PD-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-042 — No emulator available here models the DesignWare I2C controller, so the evidence for…", path: "tarwin/decisions/pd/pd-042-no-emulator-available-here-models-the-designware-i2c-28f79b90")
enum DecisionPD042NoEmulatorAvailableHereModelsThe28F79B90 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        No emulator available here models the DesignWare I2C controller, so the evidence for `drivers/i2c-designware` is `DesignWareI2CSimulation`, a register-level model written from the controller's documented behavior, which also records as findings what real hardware would not tolerate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The same position as PD-038 for I2C HID devices: a model with an oracle is the strongest evidence that can run here; the README says nothing has run against hardware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2456, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
