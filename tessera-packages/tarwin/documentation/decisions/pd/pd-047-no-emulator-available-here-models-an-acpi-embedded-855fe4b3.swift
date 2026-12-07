import DocKit

/// DocKit conversion of `PD-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-047 — No emulator available here models an ACPI embedded controller (QEMU's PC machines have…", path: "tarwin/decisions/pd/pd-047-no-emulator-available-here-models-an-acpi-embedded-855fe4b3")
enum DecisionPD047NoEmulatorAvailableHereModelsAn855FE4B3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        No emulator available here models an ACPI embedded controller (QEMU's PC machines have none), so the evidence for `drivers/acpi-ec` is `EmbeddedControllerSimulation`, a register-level model written from the ACPI specification's description of the interface (chapter 12), with an oracle for what a real controller would not tolerate, and firmware compiled by ACPICA's `iasl` run on the platform's interpreter.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The same position as PD-038 and PD-042. The README says nothing has run against hardware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2498, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
