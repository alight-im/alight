import DocKit

/// DocKit conversion of `AH-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-060 — Section 5.2 has the firmware tables be \"ACPI 6.4 or later on UEFI systems; device tree…", path: "tarwin/decisions/ah/ah-060-section-5-2-has-the-firmware-tables-be-07df6042")
enum DecisionAH060Section52HasTheFirmware07DF6042 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 5.2 has the firmware tables be "ACPI 6.4 or later on UEFI systems; device tree otherwise" and says nothing of what a hosted machine's tables hold. `HostedMachine.acpiTables(_:at:configurationSpaces:)` (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareACPI.swift`) writes the machine `firmwareTree` writes as ACPI 6.4 tables in the Arm style the tree already has: a hardware-reduced FADT with PSCI over HVC, a MADT with one GICC per CPU (the boot CPU first, UID and MPIDR the CPU index) and one version 3 distributor, GTDT, PPTT, SPCR for a 16550 or PL011 console, MCFG for the configuration spaces given, and a DSDT with an `ACPI0007` device per CPU carrying `_LPI` (the wait as the FFH address `0xFFFFFFFF`, a table state as the same PSCI power state the tree gives it) and a `PRP0001` device per board device with `_CRS` and a `_DSD` `compatible`. Interrupt numbers are the machine's vector numbers (a line is `firstLineVector + line`, as `acpiInterrupt(ofLine:)` says). The hosted interrupt controller has no register window, so the MADT's base addresses are zero. The tables must lie whole in one of the board's reserved ranges; a console the SPCR has no interface type for, like any board the tree refuses, has no tables. Operating points and thermal zones are not stated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A package that reads ACPI (processors from the MADT, idle states from `_LPI`, the console from the SPCR, configuration spaces from the MCFG) could only be tested on bytes its own tests wrote; the hosted machine now writes them from the machine the test then runs on, so the reading and the running agree or the test fails. Keeping the tree's numbering and power states makes the two descriptions of one machine interchangeable. ACPI states operating points and temperatures through register interfaces and control methods (CPPC, `_TMP`) that the hosted machine has no hardware behind; a table naming registers that do nothing would be a description of a machine that is not there. Refusing a board that cannot be stated exactly is the tree's rule (AH-058) applied to the tables.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2068, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
