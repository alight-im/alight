import DocKit

/// DocKit conversion of `BO-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-135 — aarch64 PSCI mechanism admission binds its complete firmware evidence to the immutable…", path: "tarwin/decisions/bo/bo-135-aarch64-psci-mechanism-admission-binds-its-complete-7dfe0de5")
enum DecisionBO135Aarch64PsciMechanismAdmissionBindsIts7DFE0DE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 PSCI mechanism admission binds its complete firmware evidence to the immutable handoff memory ownership map before the mechanism artifact exists, exactly as processor inventory and the wakeup mailbox do. `scanTreePSCI` returns the exact consumed tree byte count of the one-pass `/psci` parse, and `locateACPIAArch64PSCI` carries the checksum-covered RSDP, XSDT and fixed-table extents through `ACPIAArch64PSCILocation`; `admitTreePSCI` and `admitACPIAArch64PSCI` remain the compatibility surfaces returning only the mechanism answer. `EarlyBootComposition.admitAArch64PSCI` requires the same pinned memory-map bytes at the immutable block's admitted map address before binding. On the device-tree path the complete tree extent is bound with the inventory binding's exact evidence (`psciTreeOwnership`); on the fixed-ACPI-table path the binder rewalks every descriptor over the root, XSDT and fixed table (`bindACPIAArch64PSCIOwnership`) because the BO-133 inventory chain covers the MADT and never the fixed table, so allocator overlap or missing non-allocator backing of the FADT is exact per-table evidence (`psciACPIOwnership`) rather than a coverage question. Validation remains inert and one-shot: a refusal leaves the mechanism artifact absent so a corrected caller can still admit, and allocator-owned or unbacked bytes can never become startup-doorbell authority merely because they parsed or checksummed in one reading.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Startup-doorbell authority can never treat allocator-owned or unbacked firmware bytes as processor-startup evidence merely because they parsed or checksummed in one reading. The PSCI mechanism answer is the machine's aarch64 processor-startup authority, so its device-tree or fixed-ACPI-table bytes must be proven immutable before the mechanism artifact exists, with overlap and coverage failures exact per table rather than a later binding ambiguity (ACPI 6.6 §5.2, DTSpec v0.4, with BO-132, BO-133, BO-124 and BO-110).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 100, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
