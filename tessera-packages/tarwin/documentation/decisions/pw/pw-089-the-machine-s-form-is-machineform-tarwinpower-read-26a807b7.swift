import DocKit

/// DocKit conversion of `PW-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-089 — The machine's form is MachineForm (TarwinPower), read by deviceTreeMachineForm from the…", path: "tarwin/decisions/pw/pw-089-the-machine-s-form-is-machineform-tarwinpower-read-26a807b7")
enum DecisionPW089TheMachineSFormIsMachineform26A807B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The machine's form is `MachineForm` (`TarwinPower`), read by `deviceTreeMachineForm` from the root node's `chassis-type` and by `fixedAcpiMachineForm` from the FADT's `Preferred_PM_Profile` (both in `TarwinPowerFirmware`). Handheld, where skin temperature applies, is convertible, tablet, handset and watch; mobile, where connected standby is offered, is those and laptop. `SystemSleep.init(…form:)` and `ThermalZones.evaluate(now:form:)` take the two facts from it. ACPI profiles map: desktop and workstation to desktop, mobile to laptop, the three server profiles to server, appliance PC to embedded, tablet to tablet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.1 says connected standby is "on mobile devices" and §26.4 rule 3 says skin targets apply "to handheld devices" without saying how the kernel knows which it runs on; both were a caller's boolean with no source. The two firmware fields are the only standard statements of form. A laptop rests on a desk or a lap through its base, whose temperature is a skin zone only when the board gives one, so it is not required to have one; a convertible is held as a tablet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1873, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
