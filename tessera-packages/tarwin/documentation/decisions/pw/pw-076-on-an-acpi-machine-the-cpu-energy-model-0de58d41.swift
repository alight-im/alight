import DocKit

/// DocKit conversion of `PW-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-076 — On an ACPI machine the CPU energy model of §26.5 is read by acpiPerformanceStates…", path: "tarwin/decisions/pw/pw-076-on-an-acpi-machine-the-cpu-energy-model-0de58d41")
enum DecisionPW076OnAnAcpiMachineTheCpu0DE58D41 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On an ACPI machine the CPU energy model of §26.5 is read by `acpiPerformanceStates` (product `TarwinPowerACPI`): each kernel CPU's own `_PSS`, matched to the CPU by `_UID` as for idle states (PW-064), into caller-pinned tables. A state's frequency is the table's megahertz as hertz and its power the table's milliwatts as microwatts; states are kept ascending in frequency, each with its position in the firmware's order. A state whose power is zero or does not fit 32 bits of microwatts has no energy point and stays in the state table. CPUs whose `_PSS` is the same share one slice of states and of energy points; a CPU without a `_PSS` has an empty range. `acpiSchedulerPowerStates` gives tarwin-sched's `CPUFirmwarePowerState` values with performance in megahertz.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.5 computes CPU energy from the energy model and §12.6 rule 1 names ACPI as a source of it; until now only the devicetree had a decoder (PW-072). `_PSS` (ACPI 6.5 §8.4.5.2) is the one ACPI object that states power per operating point. The ledger never interpolates or estimates a rate (PW-024, PW-073), so a state without stated power stays out of the model. `_PSS` is listed fastest first while the exact-frequency lookup wants ascending order; the kept position is what `_PPC` counts in.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1860, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
