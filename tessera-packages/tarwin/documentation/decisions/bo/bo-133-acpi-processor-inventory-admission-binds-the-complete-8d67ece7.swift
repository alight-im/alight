import DocKit

/// DocKit conversion of `BO-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-133 — ACPI processor inventory admission binds the complete checksum-covered root chain to…", path: "tarwin/decisions/bo/bo-133-acpi-processor-inventory-admission-binds-the-complete-8d67ece7")
enum DecisionBO133AcpiProcessorInventoryAdmissionBindsThe8D67ECE7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI processor inventory admission binds the complete checksum-covered root chain to the immutable handoff memory ownership evidence before the inventory artifact exists, exactly as BO-132 bound the flattened device tree. `locateACPIMADT` returns the exact RSDP, XSDT and MADT extents its one-pass validation consumed as part of the location evidence rather than re-reading mutable table memory a second time, `admitACPIProcessors` carries that chain evidence with the inventory count, and `EarlyBootComposition.admitACPIProcessorInventory` requires the same pinned memory-map bytes at the immutable block's admitted map address before binding. The binder rewalks every descriptor rather than trusting an earlier parse: short bytes are substitution evidence, malformed or incomplete bytes are mutation evidence, any overlap of the RSDP, XSDT or MADT extent with allocator-usable memory is terminal before coverage questions and is named per table, and incomplete coverage of any table is exact non-allocator backing evidence named per table. Inventory parsing remains one pass over the immutable root discovered from the handoff, and composition state changes only after both inventory validation and ownership validation succeed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Processor publication can never treat allocator-owned or unbacked ACPI bytes as immutable CPU evidence: the checksum-covered root chain is the machine's CPU inventory, so its bytes must be proven immutable before the inventory artifact exists, with overlap and coverage failures named per table so substitution, mutation and backing evidence stay exact (ACPI 6.6 §5.2, with BO-110).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 125, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
