import DocKit

/// DocKit conversion of `VM-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-038 — An x64 machine is described to a non-Tessera guest by ACPI tables tvmm composes…", path: "tarwin/decisions/vm/vm-038-an-x64-machine-is-described-to-a-non-6546f894")
enum DecisionVM038AnX64MachineIsDescribedTo6546F894 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 machine is described to a non-Tessera guest by ACPI tables tvmm composes (`tvmm/Sources/TVMM/X64Acpi.swift`): a hardware-reduced FADT, a MADT with one local APIC entry per CPU slot of the topology (enabled for the boot set only), an MCFG for the single ECAM segment, and a DSDT holding one PCI host bridge whose resources are bus 0 and the PCI memory window. There is no I/O APIC, PIC, PIT or CMOS clock; devices interrupt through MSI-X only. Power control is two guest-visible I/O ports the embedder chooses (`TvmmX64PowerControl`): the FADT sleep-control register, where writing sleep type 5 with the enable bit ends the machine as a shutdown, a sleep-status register that reads zero, and the FADT reset register, where the reset value ends it as a reset. The machine runtime decodes exactly those ports; every other port stays a bus hole. Entry code and data segments are page-granular with a full limit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hardware-reduced profile is the smallest description a current Linux or Windows kernel boots from, and it needs no legacy device model. Sleep-control and reset registers are the ACPI-defined power interface of that profile, so no AML method or embedded controller has to be emulated. A full limit without the granularity bit is refused by VT-x at entry, which is where the earlier byte-granular code segment failed on real hardware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1903, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
