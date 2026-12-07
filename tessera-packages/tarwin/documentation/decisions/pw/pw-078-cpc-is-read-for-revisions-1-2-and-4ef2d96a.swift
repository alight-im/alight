import DocKit

/// DocKit conversion of `PW-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-078 — _CPC is read for revisions 1, 2 and 3 (17, 21 and 23 entries) into AcpiCollaborativeControl.", path: "tarwin/decisions/pw/pw-078-cpc-is-read-for-revisions-1-2-and-4ef2d96a")
enum DecisionPW078CpcIsReadForRevisions14EF2D96A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `_CPC` is read for revisions 1, 2 and 3 (17, 21 and 23 entries) into `AcpiCollaborativeControl`. Each entry is `AcpiPerformanceValue`: a number firmware states, a register the port reads, or absent (a null register descriptor, or zero for an entry that may be left out). Highest, nominal, lowest nonlinear and lowest performance and the reference and delivered counter registers are required; the levels stated as numbers must not decrease in that order from lowest to highest. `firmwareCapacity` is tarwin-sched's `CPUFirmwareCapacity.acpiCPPC` when highest and nominal are stated numbers. `_CPC` gives no energy points.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §12.7's capacity evidence on ACPI machines is CPPC (`CPUFirmwareCapacitySource.acpiCPPC`), and nothing decoded it. ACPI 6.5 §8.4.6.1 lets most entries be an integer or a register; a register in a platform channel or a model-specific register is the port's to read, so the decoder hands it over instead of guessing a value. CPPC's scale is abstract performance with no power, so a CPPC-only processor has no energy model and its run time is unmodelled rather than charged at an invented rate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1862, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
