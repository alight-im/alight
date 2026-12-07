import DocKit

/// DocKit conversion of `DV-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-114 — Section 18.1 makes interrupt remapping mandatory on x64 and names the I/O APIC, whose…", path: "tarwin/decisions/dv/dv-114-section-18-1-makes-interrupt-remapping-mandatory-on-e5c2a50f")
enum DecisionDV114Section181MakesInterruptRemappingE5C2A50F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 18.1 makes interrupt remapping mandatory on x64 and names the I/O APIC, whose requests are remapped like a device's, but an I/O APIC or HPET block is not a PCI function, and the sections do not say how the kernel learns the identifier its requests carry. `firmwareVtdInterruptSource` (`tarwin-device/Sources/TarwinDevice/Dmar.swift`) and `firmwareAmdViInterruptSource` (`Ivrs.swift`) read it from the firmware's remapping table for a `FirmwareInterruptSource` (an I/O APIC by its identifier, a timer block by its number): the DMAR scope of that kind and enumeration identifier, or the IVRS special-device entry of that variety and handle. Choices where the section is silent: (1) the table is held to exactly what `firmwareVtd` and `firmwareAmdVi` accept (one walk serves both questions), so a table refused for a device is refused for a controller. (2) Exactly one entry must name the source; a source named twice, by two units, or by none is refused, and a unit that covers every PCI function does not thereby cover a controller. (3) The IVRS entry's pass-through settings (firmware commonly asks for external-interrupt, NMI and INIT pass-through for the I/O APIC) are not honoured: DV-113 blocks those kinds, since Tarwin routes nothing through a legacy interrupt controller. (4) The identifier a controller raises under is still refused as a leasable requester, as before. Both lookups are one pass over the table (benchmarks `IvrsTests.testLookupsStayLinearInTheTable`, `DmarTests.testLookupsStayLinearInTheTable`). Not done here: the x64 composition that attaches the controller's table and writes remappable-format redirection entries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2661, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
