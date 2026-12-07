import DocKit

/// DocKit conversion of `TS-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-077 — Firmware CPU capacity uses ACPI CPPC highest performance on ACPI machines or the exact…", path: "tarwin/decisions/ts/ts-077-firmware-cpu-capacity-uses-acpi-cppc-highest-performance-229c5fcf")
enum DecisionTS077FirmwareCpuCapacityUsesAcpiCppc229C5FCF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Firmware CPU capacity uses ACPI CPPC highest performance on ACPI machines or the exact product of `capacity-dmips-mhz` and the CPU's maximum OPP frequency on device-tree machines, normalized with the fastest maximum-performance CPU at 1e9 parts per billion and rounded down. CPPC nominal performance is carried on the same scale. The two firmware scales never mix in one machine model. Frequency-point capacity is the state's fraction of its frequency-domain maximum (the governor's demand scale); energy is microwatts per machine-reference CPU of throughput, rounded up, using exact wide integer arithmetic for device-tree `dynamic-power-coefficient * V² * f`. A mixed scale, zero-quantized CPU, contradictory state or unrepresentable cost rejects the whole model. AML/FDT decoding stays in the platform table reader, which supplies exactly these numeric properties to tarwin-sched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.6 requires a capacity and energy model from CPPC/processor tables or device-tree properties but does not define normalization, units, rounding, or the package boundary. A machine-reference ppb capacity makes heterogeneous demand comparisons exact enough for fixed-point kernel arithmetic, while frequency selection needs a dimensionless fraction of the domain being governed. Rounding capacity down and energy cost up never overstates what a CPU can sustain or understates its cost. Failing closed is necessary because clamping or mixing units would make distinct states indistinguishable and defeat least-energy placement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1438, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
