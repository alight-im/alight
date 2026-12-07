import DocKit

/// DocKit conversion of `LD-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-064 — Validate dynamic-table placement under ELF allocation semantics: nonallocated…", path: "tarwin/decisions/ld/ld-064-validate-dynamic-table-placement-under-elf-allocation-61e0731b")
enum DecisionLD064ValidateDynamicTablePlacementUnderElf61E0731B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate dynamic-table placement under ELF allocation semantics: nonallocated `.dynsym`/`.dynstr` sections have zero image addresses and no overlap with any PT_LOAD file extent; allocated instances are byte-for-byte contained in a read-only PT_LOAD with matching file and virtual displacements.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The sections are nonloaded metadata in current producer images, but LD-060 admitted either zero or SHF_ALLOC flags. Once allocation is representable, the admission check must enforce the ELF meaning of that flag instead of letting bytes be simultaneously loaded and nonloaded, or allocated without any read-only load correspondence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1044, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
